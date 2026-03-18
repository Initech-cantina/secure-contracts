// SPDX-License-Identifier: MIT
// Damn Vulnerable DeFi v4 (https://damnvulnerabledefi.xyz)
pragma solidity =0.8.25;

import {DamnValuableToken, ERC20} from "./DamnValuableToken.sol";

/**
 * @notice Stake your Damn Valuable Tokens, to earn more Damn Valuable Tokens.
 *         Rewards are explicitly funded via `notifyRewardAmount` and capped by
 *         `periodFinish` so that reward payouts never draw from staker principal.
 */
contract DamnValuableStaking is ERC20 {
    DamnValuableToken public immutable token;
    uint256 public rate; // tokens per second (updated on notifyRewardAmount)

    uint256 public lastUpdate;
    uint256 public periodFinish; // timestamp when current reward period ends
    uint256 public rewardReserve; // remaining funded reward balance

    mapping(address staker => uint256) public stakerRewardPerToken;
    mapping(address => uint256) public rewards;

    uint256 private _rewardPerToken;

    address public owner;

    error InvalidAmount();
    error InvalidRate();
    error InvalidDuration();
    error OnlyOwner();
    error InsufficientRewardReserve();

    event RewardUpdated(address staker, uint256 rewards, uint256 rewardPerToken);
    event RewardFunded(uint256 amount, uint256 duration, uint256 newRate);

    modifier onlyOwner() {
        if (msg.sender != owner) revert OnlyOwner();
        _;
    }

    constructor(DamnValuableToken _dvt, uint256 _rate) ERC20("Damn Valuable Staked Token", "stDVT", 18) {
        if (_rate == 0) revert InvalidRate();
        token = _dvt;
        rate = _rate;
        lastUpdate = block.timestamp;
        periodFinish = block.timestamp; // no active reward period until funded
        owner = msg.sender;
    }

    /// @notice Fund the reward pool. Transfers `amount` DVT into the contract and
    ///         distributes it over `duration` seconds. If a reward period is already
    ///         active, leftover rewards are rolled into the new period.
    function notifyRewardAmount(uint256 amount, uint256 duration) external onlyOwner {
        if (duration == 0) revert InvalidDuration();

        _updateReward(address(0));

        // Pull reward tokens from the funder
        if (amount > 0) {
            token.transferFrom(msg.sender, address(this), amount);
        }

        // Roll over any remaining rewards from an active period
        uint256 leftover = 0;
        if (block.timestamp < periodFinish) {
            leftover = (periodFinish - block.timestamp) * rate;
        }

        uint256 totalReward = amount + leftover;
        rate = totalReward / duration;
        if (rate == 0) revert InvalidRate();

        rewardReserve = totalReward;
        lastUpdate = block.timestamp;
        periodFinish = block.timestamp + duration;

        emit RewardFunded(amount, duration, rate);
    }

    function _updateReward(address staker) private {
        uint256 newRewardPerToken = rewardsPerToken();
        // Track how much of the reserve has been allocated
        uint256 elapsed = _applicableTime() - lastUpdate;
        uint256 allocated = elapsed * rate;
        if (allocated > rewardReserve) {
            allocated = rewardReserve;
        }
        rewardReserve -= allocated;

        _rewardPerToken = newRewardPerToken;
        lastUpdate = _applicableTime();
        if (staker != address(0)) {
            rewards[staker] = earned(staker);
            stakerRewardPerToken[staker] = _rewardPerToken;
        }
        emit RewardUpdated(staker, rewards[staker], stakerRewardPerToken[staker]);
    }

    function stake(uint256 amount) external {
        if (amount == 0) revert InvalidAmount();

        _updateReward(msg.sender);
        _mint(msg.sender, amount);

        token.transferFrom(msg.sender, address(this), amount);
    }

    function transfer(address recipient, uint256 amount) public override returns (bool) {
        _updateReward(msg.sender);
        _updateReward(recipient);
        return super.transfer(recipient, amount);
    }

    function transferFrom(address sender, address recipient, uint256 amount) public override returns (bool) {
        _updateReward(msg.sender);
        _updateReward(recipient);
        return super.transferFrom(sender, recipient, amount);
    }

    function withdraw(uint256 amount) external returns (uint256) {
        if (amount == 0) revert InvalidAmount();

        _updateReward(msg.sender);
        _burn(msg.sender, amount);

        token.transfer(msg.sender, amount);
        return amount;
    }

    function claim() external returns (uint256) {
        _updateReward(msg.sender);
        uint256 reward = rewards[msg.sender];
        if (reward > 0) {
            // Solvency guard: ensure rewards don't eat into staked principal
            uint256 contractBalance = token.balanceOf(address(this));
            uint256 stakedPrincipal = totalSupply;
            uint256 available = contractBalance > stakedPrincipal
                ? contractBalance - stakedPrincipal
                : 0;
            if (reward > available) revert InsufficientRewardReserve();

            delete rewards[msg.sender];
            token.transfer(msg.sender, reward);
        }
        return reward;
    }

    /// @dev Returns the smaller of block.timestamp and periodFinish,
    ///      so rewards stop accruing after the funded period ends.
    function _applicableTime() private view returns (uint256) {
        return block.timestamp < periodFinish ? block.timestamp : periodFinish;
    }

    function rewardsPerToken() public view returns (uint256) {
        if (totalSupply == 0) {
            return _rewardPerToken;
        } else {
            return _rewardPerToken + ((_applicableTime() - lastUpdate) * rate * 1e18) / totalSupply;
        }
    }

    function earned(address staker) public view returns (uint256) {
        return balanceOf[staker] * (rewardsPerToken() - stakerRewardPerToken[staker]) / 1e18 + rewards[staker];
    }
}
