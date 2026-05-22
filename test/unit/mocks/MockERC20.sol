// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { ERC20 } from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @title MockERC20
/// @notice Minimal mintable ERC-20 used as a USDC stand-in in vault tests.
/// @dev    Test fixture only — no access control. `decimals()` returns 6 to
///         mirror USDC; decimals do not affect Phase 1 custody logic but a
///         realistic mock is useful for later phases.
contract MockERC20 is ERC20 {
    constructor() ERC20("Mock USDC", "mUSDC") { }

    /// @notice Mints `amount` tokens to `to`. Unrestricted — test fixture only.
    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    /// @inheritdoc ERC20
    function decimals() public pure override returns (uint8) {
        return 6;
    }
}
