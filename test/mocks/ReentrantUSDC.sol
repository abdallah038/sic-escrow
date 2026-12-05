// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @notice Test token that reenters the escrow once when value moves in or out.
contract ReentrantUSDC is ERC20 {
    address public escrow;
    bool public armed;
    bool public inbound;
    bytes public attackCalldata;
    bool public attackSucceeded;
    bytes public attackRevert;

    constructor() ERC20("Reentrant USDC", "rUSDC") {}

    function decimals() public pure override returns (uint8) {
        return 6;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function setEscrow(address escrow_) external {
        escrow = escrow_;
    }

    /// @param inbound_ True to fire when tokens arrive at the escrow. False to fire when they leave.
    function arm(bool inbound_, bytes calldata data) external {
        inbound = inbound_;
        attackCalldata = data;
        attackSucceeded = false;
        attackRevert = "";
        armed = true;
    }

    function _update(address from, address to, uint256 value) internal override {
        super._update(from, to, value);
        if (!armed || escrow == address(0)) return;
        bool hit = inbound ? to == escrow : from == escrow;
        if (!hit) return;
        armed = false;
        (bool ok, bytes memory ret) = escrow.call(attackCalldata);
        attackSucceeded = ok;
        attackRevert = ret;
    }
}
