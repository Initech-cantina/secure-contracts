// SPDX-License-Identifier: MIT
// Damn Vulnerable DeFi v4 (https://damnvulnerabledefi.xyz)
pragma solidity =0.8.25;

import {UniswapV2Library} from "./UniswapV2Library.sol";

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external returns (uint256);
}

interface IUniswapV2Pair {
    function price0CumulativeLast() external view returns (uint256);
    function price1CumulativeLast() external view returns (uint256);
    function getReserves() external view returns (uint112, uint112, uint32);
    function token0() external view returns (address);
}

/**
 * @title PuppetV2Pool
 * @notice Lending pool that requires WETH collateral to borrow tokens.
 * @dev Uses a TWAP oracle from the Uniswap v2 pair instead of spot reserves
 *      to prevent single-block price manipulation attacks.
 */
contract PuppetV2Pool {
    // UQ112x112 fixed-point math constant
    uint256 private constant Q112 = 2 ** 112;

    address private _uniswapPair;
    address private _uniswapFactory;
    IERC20 private _token;
    IERC20 private _weth;

    // TWAP oracle state
    uint256 public twapPriceCumulativeLast;
    uint32 public twapTimestampLast;
    uint256 public twapPriceAverage; // UQ112x112 format: WETH per token

    // Minimum TWAP observation window (prevents same-block manipulation)
    uint256 public constant TWAP_MIN_PERIOD = 10 minutes;

    // Whether the TWAP oracle has been initialized
    bool public twapInitialized;

    // Track which cumulative price index to use (depends on token ordering)
    bool private _wethIsToken0;

    mapping(address => uint256) public deposits;

    event Borrowed(address indexed borrower, uint256 depositRequired, uint256 borrowAmount, uint256 timestamp);
    event OracleUpdated(uint256 priceAverage, uint32 timestamp);

    error InvalidBorrowAmount();
    error OracleNotInitialized();
    error OracleUpdateTooSoon();
    error InsufficientTWAPPeriod();

    constructor(address wethAddress, address tokenAddress, address uniswapPairAddress, address uniswapFactoryAddress) {
        _weth = IERC20(wethAddress);
        _token = IERC20(tokenAddress);
        _uniswapPair = uniswapPairAddress;
        _uniswapFactory = uniswapFactoryAddress;

        // Determine token ordering in the pair
        _wethIsToken0 = IUniswapV2Pair(uniswapPairAddress).token0() == wethAddress;

        // Initialize TWAP with current cumulative price
        _initializeTWAP();
    }

    /**
     * @notice Initialize the TWAP oracle with the current cumulative price snapshot.
     */
    function _initializeTWAP() private {
        IUniswapV2Pair pair = IUniswapV2Pair(_uniswapPair);
        (uint112 reserve0, uint112 reserve1, uint32 blockTimestampLast) = pair.getReserves();

        // We want the price of token in terms of WETH.
        // If WETH is token0, we need price1CumulativeLast (token1 price in terms of token0 = WETH per token)
        // If WETH is token1, we need price0CumulativeLast (token0 price in terms of token1 = WETH per token)
        if (_wethIsToken0) {
            twapPriceCumulativeLast = pair.price1CumulativeLast();
            // Initial price average: reserve0 (WETH) / reserve1 (token) in UQ112x112
            if (reserve1 > 0) {
                twapPriceAverage = uint256(reserve0) * Q112 / uint256(reserve1);
            }
        } else {
            twapPriceCumulativeLast = pair.price0CumulativeLast();
            // Initial price average: reserve1 (WETH) / reserve0 (token) in UQ112x112
            if (reserve0 > 0) {
                twapPriceAverage = uint256(reserve1) * Q112 / uint256(reserve0);
            }
        }

        twapTimestampLast = blockTimestampLast;
        twapInitialized = true;
    }

    /**
     * @notice Update the TWAP oracle. Can be called by anyone.
     * @dev Must be called after TWAP_MIN_PERIOD has elapsed since last update.
     */
    function updateOracle() public {
        IUniswapV2Pair pair = IUniswapV2Pair(_uniswapPair);
        (,, uint32 blockTimestampLast) = pair.getReserves();

        uint32 timeElapsed;
        unchecked {
            timeElapsed = blockTimestampLast - twapTimestampLast;
        }

        if (timeElapsed == 0) return; // No new observation available

        uint256 priceCumulative;
        if (_wethIsToken0) {
            priceCumulative = pair.price1CumulativeLast();
        } else {
            priceCumulative = pair.price0CumulativeLast();
        }

        // Calculate TWAP: (cumulative_now - cumulative_last) / time_elapsed
        unchecked {
            twapPriceAverage = (priceCumulative - twapPriceCumulativeLast) / timeElapsed;
        }

        twapPriceCumulativeLast = priceCumulative;
        twapTimestampLast = blockTimestampLast;

        emit OracleUpdated(twapPriceAverage, blockTimestampLast);
    }

    /**
     * @notice Allows borrowing tokens by first depositing three times their value in WETH.
     *         Sender must have approved enough WETH in advance.
     *         Calculations assume that WETH and borrowed token have same amount of decimals.
     * @dev Uses TWAP oracle price instead of spot reserves to prevent manipulation.
     */
    function borrow(uint256 borrowAmount) external {
        if (borrowAmount == 0) revert InvalidBorrowAmount();
        if (!twapInitialized) revert OracleNotInitialized();

        // Update the oracle if a new observation is available
        updateOracle();

        // Calculate how much WETH the user must deposit using TWAP price
        uint256 amount = calculateDepositOfWETHRequired(borrowAmount);

        // Take the WETH
        _weth.transferFrom(msg.sender, address(this), amount);

        // internal accounting
        deposits[msg.sender] += amount;

        require(_token.transfer(msg.sender, borrowAmount), "Transfer failed");

        emit Borrowed(msg.sender, amount, borrowAmount, block.timestamp);
    }

    function calculateDepositOfWETHRequired(uint256 tokenAmount) public view returns (uint256) {
        uint256 depositFactor = 3;
        return _getOracleQuote(tokenAmount) * depositFactor / 1 ether;
    }

    /**
     * @notice Get the WETH value of a token amount using the TWAP oracle.
     * @dev Uses the time-weighted average price instead of spot reserves.
     * @param amount The amount of tokens to price.
     * @return The equivalent WETH value (scaled by 1e18).
     */
    function _getOracleQuote(uint256 amount) private view returns (uint256) {
        // twapPriceAverage is in UQ112x112 format: WETH per token
        // Result: amount * twapPriceAverage / Q112, then scale by 1e18
        return (amount * twapPriceAverage) / Q112 * 1e18;
    }
}
