// SPDX-License-Identifier: MIT
// Damn Vulnerable DeFi v4 (https://damnvulnerabledefi.xyz)
pragma solidity =0.8.25;

contract AuthorizerUpgradeable {
    uint256 public needsInit = 1;
    mapping(address => mapping(address => uint256)) private wards;

    event Rely(address indexed usr, address aim);

    error AlreadyInitialized();

    constructor() {
        needsInit = 0; // freeze implementation
    }

    /**
     * @notice Initialize the authorizer with a set of wards and their aims.
     *         Can only be called once. After initialization, needsInit is set
     *         to 0 and cannot be re-opened.
     */
    function init(address[] memory _wards, address[] memory _aims) external {
        // Use a strict equality check: only proceed if needsInit is exactly 1.
        // This prevents the storage collision attack where a non-zero proxy
        // variable (e.g., an address) in slot 0 would pass a != 0 check.
        if (needsInit != 1) revert AlreadyInitialized();

        for (uint256 i = 0; i < _wards.length; i++) {
            _rely(_wards[i], _aims[i]);
        }
        needsInit = 0;
    }

    function _rely(address usr, address aim) private {
        wards[usr][aim] = 1;
        emit Rely(usr, aim);
    }

    function can(address usr, address aim) external view returns (bool) {
        return wards[usr][aim] == 1;
    }
}
