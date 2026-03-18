// SPDX-License-Identifier: MIT
// Damn Vulnerable DeFi v4 (https://damnvulnerabledefi.xyz)
pragma solidity =0.8.25;

import {Address} from "@openzeppelin/contracts/utils/Address.sol";
import {Context} from "@openzeppelin/contracts/utils/Context.sol";

abstract contract Multicall is Context {
    function multicall(bytes[] calldata data) external virtual returns (bytes[] memory results) {
        // Resolve the authenticated sender once from the outer call context.
        // When called via a trusted ERC2771 forwarder, _msgSender() reads the
        // last 20 bytes of the *outer* msg.data — the only place the forwarder
        // appends the authenticated signer address.
        //
        // Without this, each delegated subcall replaces msg.data with
        // attacker-controlled bytes while msg.sender remains the forwarder,
        // allowing the attacker to spoof any address as _msgSender().
        bool calledByForwarder = _isForwarder();

        results = new bytes[](data.length);
        for (uint256 i = 0; i < data.length; i++) {
            // If the outer call came through the trusted forwarder, append the
            // authenticated sender to each subcall so that _msgSender() in the
            // delegated context resolves to the real signer, not an
            // attacker-chosen suffix.
            if (calledByForwarder) {
                results[i] = Address.functionDelegateCall(
                    address(this),
                    abi.encodePacked(data[i], _msgSender())
                );
            } else {
                results[i] = Address.functionDelegateCall(address(this), data[i]);
            }
        }
        return results;
    }

    /// @dev Returns true when the current call originates from a trusted
    /// ERC2771 forwarder. Derived contracts that implement ERC2771 should
    /// override this to check `msg.sender == trustedForwarder`.
    function _isForwarder() internal view virtual returns (bool) {
        return false;
    }
}
