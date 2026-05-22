// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { ERC1155 } from "@openzeppelin/contracts/token/ERC1155/ERC1155.sol";

/// @title MockERC1155
/// @notice Minimal mintable ERC-1155 used as a Polymarket CTF outcome-token
///         stand-in in vault tests.
/// @dev    Test fixture only — no access control.
contract MockERC1155 is ERC1155 {
    constructor() ERC1155("") { }

    /// @notice Mints `amount` of token `id` to `to`. Unrestricted — test fixture only.
    function mint(address to, uint256 id, uint256 amount) external {
        _mint(to, id, amount, "");
    }
}
