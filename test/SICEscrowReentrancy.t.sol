// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {SICEscrow} from "../src/SICEscrow.sol";
import {ReentrantUSDC} from "./mocks/ReentrantUSDC.sol";

/// @notice A malicious settlement token reenters during transfer. The guard rejects the inner call
///         and the outer settlement still pays exactly once.
contract SICEscrowReentrancyTest is Test {
    ReentrantUSDC internal token;
    SICEscrow internal escrow;

    address internal poster;
    address internal worker;
    address internal treasury;
    address internal arbiter;

    function setUp() public {
        token = new ReentrantUSDC();
        poster = makeAddr("poster");
        worker = makeAddr("worker");
        treasury = makeAddr("treasury");
        arbiter = makeAddr("arbiter");
        escrow = new SICEscrow(address(token), treasury, arbiter, 50, 60, false);
        token.setEscrow(address(escrow));
        token.mint(poster, 10_000_000);
        vm.prank(poster);
        token.approve(address(escrow), type(uint256).max);
    }

    function test_reentrancy_postCannotCancel() public {
        uint256 amount = 1_000_000;
        uint256 posterBefore = token.balanceOf(poster);
        token.arm(true, abi.encodeWithSignature("cancelTask(uint256)", uint256(1)));

        vm.prank(poster);
        uint256 id = escrow.postTask(amount, uint64(block.timestamp + 1 days), keccak256("spec"));

        _assertGuarded();
        assertEq(id, 1);
        assertEq(uint8(escrow.getTask(id).status), uint8(SICEscrow.Status.Open));
        assertEq(token.balanceOf(address(escrow)), amount);
        assertEq(token.balanceOf(poster), posterBefore - amount);
        assertEq(escrow.totalEscrowed(), amount);
    }

    function test_reentrancy_acceptDoesNotDoublePay() public {
        uint256 id = _throughSubmit(1_000_000);
        token.arm(false, abi.encodeWithSignature("acceptTask(uint256)", id));

        vm.prank(poster);
        escrow.acceptTask(id);

        _assertGuarded();
        _assertPaidOnce();
    }

    function test_reentrancy_acceptCannotFinalizeAgain() public {
        uint256 id = _throughSubmit(1_000_000);
        token.arm(false, abi.encodeWithSignature("finalizeTask(uint256)", id));

        vm.prank(poster);
        escrow.acceptTask(id);

        _assertGuarded();
        _assertPaidOnce();
    }

    function test_reentrancy_acceptCannotRefund() public {
        uint256 amount = 1_000_000;
        uint256 posterBefore = token.balanceOf(poster);
        uint256 id = _throughSubmit(amount);
        token.arm(false, abi.encodeWithSignature("refundTask(uint256)", id));

        vm.prank(poster);
        escrow.acceptTask(id);

        _assertGuarded();
        _assertPaidOnce();
        assertEq(token.balanceOf(poster), posterBefore - amount);
    }

    function _throughSubmit(uint256 amount) internal returns (uint256 id) {
        vm.prank(poster);
        id = escrow.postTask(amount, uint64(block.timestamp + 7 days), keccak256("spec"));
        vm.prank(worker);
        escrow.claimTask(id);
        vm.prank(worker);
        escrow.submitResult(id, keccak256("result"));
    }

    function _assertPaidOnce() internal view {
        assertEq(token.balanceOf(worker), 995_000, "worker paid once");
        assertEq(token.balanceOf(treasury), 5_000, "fee once");
        assertEq(token.balanceOf(address(escrow)), 0, "escrow empty");
        assertEq(escrow.totalEscrowed(), 0, "liability cleared");
        assertEq(uint8(escrow.getTask(1).status), uint8(SICEscrow.Status.Accepted));
    }

    function _assertGuarded() internal view {
        assertFalse(token.armed(), "hook did not run");
        assertFalse(token.attackSucceeded(), "reentrant call succeeded");
        bytes memory reason = token.attackRevert();
        assertGe(reason.length, 4);
        bytes4 sel;
        assembly {
            sel := mload(add(reason, 32))
        }
        assertEq(sel, bytes4(keccak256("ReentrancyGuardReentrantCall()")));
    }
}
