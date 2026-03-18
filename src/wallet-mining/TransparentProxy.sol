// SPDX-License-Identifier: MIT
// Damn Vulnerable DeFi v4 (https://damnvulnerabledefi.xyz)
pragma solidity =0.8.25;

import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {ERC1967Utils} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Utils.sol";
import {AuthorizerUpgradeable} from "./AuthorizerUpgradeable.sol";

/**
 * @notice Transparent proxy with an upgrader role handled by its admin.
 *
 * The upgrader address is stored in an unstructured storage slot (similar to
 * EIP-1967) to avoid collisions with the implementation's storage layout.
 */
contract TransparentProxy is ERC1967Proxy {
    // keccak256("transparent.proxy.upgrader") - 1
    bytes32 private constant _UPGRADER_SLOT = 0x9e4a7c5c2f17e5b0f7b8e7a2d3c6f1a4e8b9d0c3f5a7e2b1d4c6a8f0e3b5d7;

    constructor(address _logic, bytes memory _data) ERC1967Proxy(_logic, _data) {
        ERC1967Utils.changeAdmin(msg.sender);
        _setUpgrader(msg.sender);
    }

    function upgrader() public view returns (address _upgrader) {
        assembly {
            _upgrader := sload(_UPGRADER_SLOT)
        }
    }

    function setUpgrader(address who) external {
        require(msg.sender == ERC1967Utils.getAdmin(), "!admin");
        _setUpgrader(who);
    }

    function _setUpgrader(address who) private {
        assembly {
            sstore(_UPGRADER_SLOT, who)
        }
    }

    function isUpgrader(address who) public view returns (bool) {
        return who == upgrader();
    }

    function _fallback() internal override {
        if (isUpgrader(msg.sender)) {
            require(msg.sig == bytes4(keccak256("upgradeToAndCall(address, bytes)")));
            _dispatchUpgradeToAndCall();
        } else {
            super._fallback();
        }
    }

    function _dispatchUpgradeToAndCall() private {
        (address newImplementation, bytes memory data) = abi.decode(msg.data[4:], (address, bytes));
        ERC1967Utils.upgradeToAndCall(newImplementation, data);
    }
}
