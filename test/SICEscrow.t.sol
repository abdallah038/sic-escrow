// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {MockUSDC} from "../src/MockUSDC.sol";
import {SICEscrow} from "../src/SICEscrow.sol";

/// @notice Keeps 1% of every transfer. Used to prove the escrow refuses a short credit.
contract ShortTransferToken is ERC20 {
    constructor() ERC20("Short USDC", "sUSDC") {}

    function decimals() public pure override returns (uint8) {
        return 6;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function _update(address from, address to, uint256 value) internal override {
        if (from != address(0) && to != address(0) && value >= 100) {
            uint256 fee = value / 100;
            super._update(from, to, value - fee);
            super._update(from, address(0), fee);
            return;
        }
        super._update(from, to, value);
    }
}

contract FalseReturnToken {
    function balanceOf(address) external pure returns (uint256) {
        return 0;
    }

    function transferFrom(address, address, uint256) external pure returns (bool) {
        return false;
    }
}

contract SICEscrowTest is Test {
    event TaskPosted(
        uint256 indexed taskId,
        address indexed poster,
        uint256 amount,
        uint64 deadline,
        bytes32 specHash,
        uint16 feeBpsSnapshot
    );
    event TaskAccepted(uint256 indexed taskId, address indexed worker, uint256 workerNet, uint256 fee);
    event TaskRefunded(uint256 indexed taskId, address indexed poster, uint256 amount);
    event TaskCancelled(uint256 indexed taskId, address indexed poster, uint256 amount);
    event FeeBpsUpdated(uint16 previousFeeBps, uint16 newFeeBps);
    event FeeRecipientUpdated(address indexed previousRecipient, address indexed newRecipient);
    event NewTasksPauseUpdated(bool paused);

    uint64 internal constant REVIEW_WINDOW = 60;
    uint256 internal constant STARTING_MINT = 100_000_000_000_000;

    MockUSDC internal usdc;
    SICEscrow internal escrow;

    address internal poster;
    address internal worker;
    address internal treasury;
    address internal arbiter;
    address internal stranger;

    function setUp() public {
        usdc = new MockUSDC();
        poster = makeAddr("poster");
        worker = makeAddr("worker");
        treasury = makeAddr("treasury");
        arbiter = makeAddr("arbiter");
        stranger = makeAddr("stranger");
        escrow = new SICEscrow(address(usdc), treasury, arbiter, 50, REVIEW_WINDOW, false);

        usdc.mint(poster, STARTING_MINT);
        vm.prank(poster);
        usdc.approve(address(escrow), type(uint256).max);

        vm.label(address(usdc), "USDC");
        vm.label(address(escrow), "ESCROW");
        vm.label(poster, "POSTER");
        vm.label(worker, "WORKER");
        vm.label(treasury, "TREASURY");
        vm.label(arbiter, "ARBITER");
    }

    function test_immutables_andVersion() public view {
        assertEq(address(escrow.usdc()), address(usdc));
        assertEq(escrow.arbiter(), arbiter);
        assertEq(escrow.feeRecipient(), treasury);
        assertEq(escrow.feeBps(), 50);
        assertEq(escrow.MAX_FEE_BPS(), 99);
        assertEq(escrow.BPS_DENOMINATOR(), 10_000);
        assertEq(escrow.reviewWindow(), REVIEW_WINDOW);
        assertEq(escrow.VERSION(), "SICEscrow-0.3.0");
        assertEq(escrow.maxTaskAmount(), 100e6);
        assertEq(escrow.maxTotalEscrowed(), 1_000e6);
        assertEq(escrow.ABSOLUTE_MAX_TASK_AMOUNT(), escrow.maxTaskAmount());
        assertEq(escrow.ABSOLUTE_MAX_TVL(), escrow.maxTotalEscrowed());
        assertFalse(escrow.mainnetEnabled());
        assertEq(escrow.BASE_MAINNET_CHAIN_ID(), 8453);
        assertEq(escrow.owner(), address(this));
        assertEq(escrow.totalEscrowed(), 0);
        assertEq(escrow.nextTaskId(), 1);
        assertFalse(escrow.newTasksPaused());
        assertEq(escrow.ANVIL_CHAIN_ID(), 31337);
        assertEq(escrow.BASE_SEPOLIA_CHAIN_ID(), 84532);
        assertEq(usdc.decimals(), 6);
    }

    function test_happyPath_oneHundredUsdc_feeIsHalfUsdc() public {
        uint256 amount = 100_000_000;
        uint64 deadline = uint64(block.timestamp + 7 days);
        bytes32 spec = keccak256("spec");
        bytes32 result = keccak256("result");
        uint256 posterBefore = usdc.balanceOf(poster);

        vm.expectEmit(true, true, false, true, address(escrow));
        emit TaskPosted(1, poster, amount, deadline, spec, 50);
        vm.prank(poster);
        uint256 id = escrow.postTask(amount, deadline, spec);

        assertEq(id, 1);
        assertEq(escrow.totalEscrowed(), amount);
        assertEq(usdc.balanceOf(address(escrow)), amount);

        vm.prank(worker);
        escrow.claimTask(id);
        vm.prank(worker);
        escrow.submitResult(id, result);

        SICEscrow.Task memory task = escrow.getTask(id);
        assertEq(uint8(task.status), uint8(SICEscrow.Status.Submitted));
        assertEq(task.feeBpsSnapshot, 50);
        assertEq(task.poster, poster);
        assertEq(task.worker, worker);
        assertEq(task.specHash, spec);
        assertEq(task.resultHash, result);

        (uint256 previewNet, uint256 previewFee, uint256 previewRefund) = escrow.previewRelease(id);
        assertEq(previewNet, 99_500_000);
        assertEq(previewFee, 500_000);
        assertEq(previewRefund, 0);

        vm.expectEmit(true, true, false, true, address(escrow));
        emit TaskAccepted(id, worker, 99_500_000, 500_000);
        vm.prank(poster);
        escrow.acceptTask(id);

        assertEq(usdc.balanceOf(poster), posterBefore - amount, "poster");
        assertEq(usdc.balanceOf(worker), 99_500_000, "worker");
        assertEq(usdc.balanceOf(treasury), 500_000, "treasury");
        assertEq(usdc.balanceOf(address(escrow)), 0, "escrow");
        assertEq(escrow.totalEscrowed(), 0);
        assertEq(uint8(escrow.getTask(id).status), uint8(SICEscrow.Status.Accepted));
        assertEq(escrow.getTask(id).amount, 0);
    }

    function test_feeRounding_table() public {
        _assertSettlement(1, 50, 0);
        _assertSettlement(199, 50, 0);
        _assertSettlement(200, 50, 1);
        _assertSettlement(201, 50, 1);
        _assertSettlement(10_000, 50, 50);
        _assertSettlement(1_000_000, 50, 5_000);
        _assertSettlement(100_000_000, 50, 500_000);
        _assertSettlement(1_000_000, 0, 0);
        _assertSettlement(100, 99, 0);
        _assertSettlement(101, 99, 0);
        _assertSettlement(102, 99, 1);
        _assertSettlement(10_000, 99, 99);
    }

    function test_feeSnapshot_laterIncreaseDoesNotAffectPostedTask() public {
        uint256 amount = 100_000_000;
        uint256 first = _throughSubmit(amount);
        escrow.setFeeBps(99);
        uint256 second = _throughSubmit(amount);

        uint256 treasuryBefore = usdc.balanceOf(treasury);
        uint256 workerBefore = usdc.balanceOf(worker);
        vm.prank(poster);
        escrow.acceptTask(first);
        assertEq(usdc.balanceOf(treasury) - treasuryBefore, 500_000, "posted at 50 bps");
        assertEq(usdc.balanceOf(worker) - workerBefore, 99_500_000);

        treasuryBefore = usdc.balanceOf(treasury);
        workerBefore = usdc.balanceOf(worker);
        vm.prank(poster);
        escrow.acceptTask(second);
        assertEq(usdc.balanceOf(treasury) - treasuryBefore, 990_000, "posted at 99 bps");
        assertEq(usdc.balanceOf(worker) - workerBefore, amount - 990_000);
    }

    function test_feeRecipientRotation_doesNotChangeWorkerNet() public {
        uint256 amount = 100_000_000;
        uint256 id = _throughSubmit(amount);
        address next = makeAddr("newTreasury");

        vm.expectEmit(true, true, false, true, address(escrow));
        emit FeeRecipientUpdated(treasury, next);
        escrow.setFeeRecipient(next);

        vm.prank(poster);
        escrow.acceptTask(id);

        assertEq(usdc.balanceOf(treasury), 0);
        assertEq(usdc.balanceOf(next), 500_000);
        assertEq(usdc.balanceOf(worker), 99_500_000);
    }

    function test_feeCap_constructorAndSetterRejectAbove99Bps() public {
        vm.expectRevert(abi.encodeWithSignature("FeeExceedsCap(uint16,uint16)", uint16(100), uint16(99)));
        new SICEscrow(address(usdc), treasury, arbiter, 100, REVIEW_WINDOW, false);

        vm.expectRevert(abi.encodeWithSignature("FeeExceedsCap(uint16,uint16)", type(uint16).max, uint16(99)));
        new SICEscrow(address(usdc), treasury, arbiter, type(uint16).max, REVIEW_WINDOW, false);

        SICEscrow atCap = new SICEscrow(address(usdc), treasury, arbiter, 99, REVIEW_WINDOW, false);
        assertEq(atCap.feeBps(), 99);
        assertEq(atCap.MAX_FEE_BPS(), 99);

        vm.expectRevert(abi.encodeWithSignature("FeeExceedsCap(uint16,uint16)", uint16(100), uint16(99)));
        escrow.setFeeBps(100);

        vm.expectEmit(false, false, false, true, address(escrow));
        emit FeeBpsUpdated(50, 99);
        escrow.setFeeBps(99);
        assertEq(escrow.feeBps(), 99);

        escrow.setFeeBps(0);
        assertEq(escrow.feeBps(), 0);

        (bool ok,) = address(escrow).call(abi.encodeWithSignature("setMaxFeeBps(uint16)", uint16(100)));
        assertFalse(ok, "fee cap is not configurable");
        assertEq(escrow.MAX_FEE_BPS(), 99);
    }

    function testFuzz_feeAboveCapReverts(uint16 raw) public {
        uint16 bps = uint16(bound(uint256(raw), 100, uint256(type(uint16).max)));
        vm.expectRevert(abi.encodeWithSignature("FeeExceedsCap(uint16,uint16)", bps, uint16(99)));
        escrow.setFeeBps(bps);
        assertEq(escrow.feeBps(), 50);
    }

    function test_constructor_reviewWindowAndAddresses() public {
        vm.expectRevert(abi.encodeWithSignature("ReviewWindowOutOfRange(uint64)", uint64(59)));
        new SICEscrow(address(usdc), treasury, arbiter, 50, 59, false);

        SICEscrow atMax = new SICEscrow(address(usdc), treasury, arbiter, 50, uint64(30 days), false);
        assertEq(atMax.reviewWindow(), uint64(30 days));

        vm.expectRevert(abi.encodeWithSignature("ReviewWindowOutOfRange(uint64)", uint64(30 days) + 1));
        new SICEscrow(address(usdc), treasury, arbiter, 50, uint64(30 days) + 1, false);

        vm.expectRevert(abi.encodeWithSignature("ZeroAddress()"));
        new SICEscrow(address(0), treasury, arbiter, 50, REVIEW_WINDOW, false);

        vm.expectRevert(abi.encodeWithSignature("ZeroAddress()"));
        new SICEscrow(address(usdc), address(0), arbiter, 50, REVIEW_WINDOW, false);

        vm.expectRevert(abi.encodeWithSignature("ZeroAddress()"));
        new SICEscrow(address(usdc), treasury, address(0), 50, REVIEW_WINDOW, false);

        vm.expectRevert(abi.encodeWithSignature("TokenHasNoCode(address)", poster));
        new SICEscrow(poster, treasury, arbiter, 50, REVIEW_WINDOW, false);
    }

    function test_constructor_rejectsSelfAsFeeRecipient() public {
        uint64 nonce = vm.getNonce(address(this));
        address predicted = vm.computeCreateAddress(address(this), nonce);
        vm.expectRevert(abi.encodeWithSignature("FeeRecipientIsEscrow()"));
        new SICEscrow(address(usdc), predicted, arbiter, 50, REVIEW_WINDOW, false);
    }

    function test_constructor_chainAllowlist() public {
        uint256 original = block.chainid;
        uint256[4] memory blocked = [uint256(1), 8453, 11155111, 999];
        for (uint256 i; i < blocked.length; ++i) {
            vm.chainId(blocked[i]);
            vm.expectRevert(abi.encodeWithSignature("UnsupportedChain(uint256)", blocked[i]));
            new SICEscrow(address(usdc), treasury, arbiter, 50, REVIEW_WINDOW, false);
        }

        vm.chainId(1);
        vm.expectRevert(abi.encodeWithSignature("UnsupportedChain(uint256)", uint256(1)));
        new MockUSDC();

        vm.chainId(84532);
        SICEscrow onSepolia = new SICEscrow(address(usdc), treasury, arbiter, 50, REVIEW_WINDOW, false);
        assertEq(onSepolia.feeBps(), 50);
        assertEq(onSepolia.BASE_SEPOLIA_CHAIN_ID(), 84532);

        vm.chainId(original);
    }

    function test_mainnetMode_allowsOnlyBaseMainnet() public {
        uint256 original = block.chainid;

        vm.chainId(8453);
        vm.expectRevert(abi.encodeWithSignature("UnsupportedChain(uint256)", uint256(8453)));
        new SICEscrow(address(usdc), treasury, arbiter, 50, REVIEW_WINDOW, false);
        vm.expectRevert(abi.encodeWithSignature("UnsupportedChain(uint256)", uint256(8453)));
        new MockUSDC();

        SICEscrow live = new SICEscrow(address(usdc), treasury, arbiter, 50, REVIEW_WINDOW, true);
        assertTrue(live.mainnetEnabled());
        assertEq(live.feeBps(), 50);
        assertEq(live.MAX_FEE_BPS(), 99);
        assertEq(live.BASE_MAINNET_CHAIN_ID(), 8453);

        vm.chainId(1);
        vm.expectRevert(abi.encodeWithSignature("UnsupportedChain(uint256)", uint256(1)));
        new SICEscrow(address(usdc), treasury, arbiter, 50, REVIEW_WINDOW, true);

        vm.chainId(original);
    }

    function test_refund_openAfterDeadline_chargesNoFee() public {
        uint256 amount = 1_000_000;
        uint256 posterBefore = usdc.balanceOf(poster);
        uint256 id = _post(amount);
        uint64 deadline = escrow.getTask(id).deadline;

        vm.warp(deadline);
        vm.expectRevert(abi.encodeWithSignature("DeadlineNotReached()"));
        escrow.refundTask(id);

        vm.warp(uint256(deadline) + 1);
        vm.expectEmit(true, true, false, true, address(escrow));
        emit TaskRefunded(id, poster, amount);
        escrow.refundTask(id);

        assertEq(usdc.balanceOf(poster), posterBefore);
        assertEq(usdc.balanceOf(treasury), 0);
        assertEq(usdc.balanceOf(worker), 0);
        assertEq(usdc.balanceOf(address(escrow)), 0);
        assertEq(uint8(_status(id)), uint8(SICEscrow.Status.Refunded));
    }

    function test_refund_assignedUnsubmittedAfterDeadline_chargesNoFee() public {
        uint256 amount = 1_000_000;
        uint256 posterBefore = usdc.balanceOf(poster);
        uint256 id = _post(amount);
        _claim(id);

        vm.warp(uint256(escrow.getTask(id).deadline) + 1);
        vm.prank(stranger);
        escrow.refundTask(id);

        assertEq(usdc.balanceOf(poster), posterBefore);
        assertEq(usdc.balanceOf(worker), 0);
        assertEq(usdc.balanceOf(treasury), 0);
        assertEq(uint8(_status(id)), uint8(SICEscrow.Status.Refunded));
    }

    function test_cancel_whileOpen_chargesNoFee() public {
        uint256 amount = 1_000_000;
        uint256 posterBefore = usdc.balanceOf(poster);
        uint256 id = _post(amount);

        vm.expectEmit(true, true, false, true, address(escrow));
        emit TaskCancelled(id, poster, amount);
        vm.prank(poster);
        escrow.cancelTask(id);

        assertEq(usdc.balanceOf(poster), posterBefore);
        assertEq(usdc.balanceOf(treasury), 0);
        assertEq(escrow.totalEscrowed(), 0);
        assertEq(uint8(_status(id)), uint8(SICEscrow.Status.Cancelled));
    }

    function test_cancel_onlyPoster_andNotAfterClaim() public {
        uint256 id = _post(1_000_000);
        vm.prank(worker);
        vm.expectRevert(abi.encodeWithSignature("NotPoster()"));
        escrow.cancelTask(id);

        _claim(id);
        vm.prank(poster);
        vm.expectRevert(abi.encodeWithSignature("NotCancellable(uint8)", uint8(SICEscrow.Status.Assigned)));
        escrow.cancelTask(id);
    }

    function test_deadline_workInclusive_refundStrictlyAfter() public {
        uint256 amount = 1_000_000;
        uint64 deadline = uint64(block.timestamp + 100);

        vm.startPrank(poster);
        uint256 openId = escrow.postTask(amount, deadline, keccak256("open"));
        uint256 workId = escrow.postTask(amount, deadline, keccak256("work"));
        uint256 lateId = escrow.postTask(amount, deadline, keccak256("late"));
        vm.stopPrank();

        vm.warp(deadline);
        vm.prank(worker);
        escrow.claimTask(workId);
        vm.prank(worker);
        escrow.submitResult(workId, keccak256("done"));

        vm.expectRevert(abi.encodeWithSignature("DeadlineNotReached()"));
        escrow.refundTask(openId);

        vm.warp(uint256(deadline) + 1);
        vm.prank(worker);
        vm.expectRevert(abi.encodeWithSignature("DeadlinePassed()"));
        escrow.claimTask(lateId);

        uint256 posterBefore = usdc.balanceOf(poster);
        uint256 treasuryBefore = usdc.balanceOf(treasury);
        escrow.refundTask(openId);
        escrow.refundTask(lateId);

        assertEq(usdc.balanceOf(poster) - posterBefore, amount * 2);
        assertEq(usdc.balanceOf(treasury), treasuryBefore);
        assertEq(escrow.totalEscrowed(), amount);
        assertEq(usdc.balanceOf(address(escrow)), amount);

        vm.expectRevert(abi.encodeWithSignature("NotRefundable(uint8)", uint8(SICEscrow.Status.Submitted)));
        escrow.refundTask(workId);
    }

    function test_dispute_fullRefund_chargesNoFee() public {
        uint256 amount = 1_000_000;
        uint256 posterBefore = usdc.balanceOf(poster);
        uint256 id = _throughSubmit(amount);

        vm.prank(worker);
        escrow.disputeTask(id, keccak256("not delivered"));
        vm.prank(arbiter);
        escrow.resolveDispute(id, 0);

        assertEq(usdc.balanceOf(poster), posterBefore);
        assertEq(usdc.balanceOf(worker), 0);
        assertEq(usdc.balanceOf(treasury), 0);
        assertEq(uint8(_status(id)), uint8(SICEscrow.Status.Refunded));
    }

    function test_dispute_fullPay_chargesFee() public {
        uint256 amount = 1_000_000;
        uint256 posterBefore = usdc.balanceOf(poster);
        uint256 id = _throughSubmit(amount);

        vm.prank(poster);
        escrow.disputeTask(id, keccak256("checking"));
        vm.prank(arbiter);
        escrow.resolveDispute(id, 10_000);

        assertEq(usdc.balanceOf(poster), posterBefore - amount);
        assertEq(usdc.balanceOf(worker), 995_000);
        assertEq(usdc.balanceOf(treasury), 5_000);
        assertEq(uint8(_status(id)), uint8(SICEscrow.Status.Accepted));
    }

    function test_dispute_split_feeOnlyOnWorkerShare() public {
        uint256 amount = 1_000_000;
        uint256 posterBefore = usdc.balanceOf(poster);
        uint256 id = _throughSubmit(amount);

        vm.prank(poster);
        escrow.disputeTask(id, keccak256("split"));
        vm.prank(arbiter);
        escrow.resolveDispute(id, 5_000);

        assertEq(usdc.balanceOf(poster), posterBefore - amount + 500_000);
        assertEq(usdc.balanceOf(worker), 497_500);
        assertEq(usdc.balanceOf(treasury), 2_500);
        assertEq(uint8(_status(id)), uint8(SICEscrow.Status.Resolved));
    }

    function test_dispute_splitRounding_dustStaysWithPoster() public {
        uint256 amount = 10_001;
        uint256 posterBefore = usdc.balanceOf(poster);
        uint256 id = _throughSubmit(amount);

        vm.prank(poster);
        escrow.disputeTask(id, keccak256("odd"));
        vm.prank(arbiter);
        escrow.resolveDispute(id, 5_000);

        assertEq(usdc.balanceOf(worker), 4_975);
        assertEq(usdc.balanceOf(treasury), 25);
        assertEq(usdc.balanceOf(poster), posterBefore - amount + 5_001);
        assertEq(uint256(4_975) + 25 + 5_001, amount);
    }

    function test_dispute_onlyParties_andResolveGuards() public {
        uint256 id = _post(1_000_000);
        vm.prank(poster);
        vm.expectRevert(abi.encodeWithSignature("InvalidStatus(uint8)", uint8(SICEscrow.Status.Open)));
        escrow.disputeTask(id, keccak256("early"));

        _claim(id);
        _submit(id);

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSignature("NotParty()"));
        escrow.disputeTask(id, keccak256("nope"));

        vm.prank(poster);
        vm.expectRevert(abi.encodeWithSignature("EmptyHash()"));
        escrow.disputeTask(id, bytes32(0));

        vm.prank(poster);
        escrow.disputeTask(id, keccak256("reason"));

        vm.prank(worker);
        vm.expectRevert(abi.encodeWithSignature("InvalidStatus(uint8)", uint8(SICEscrow.Status.Disputed)));
        escrow.disputeTask(id, keccak256("again"));

        vm.prank(poster);
        vm.expectRevert(abi.encodeWithSignature("InvalidStatus(uint8)", uint8(SICEscrow.Status.Disputed)));
        escrow.acceptTask(id);

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSignature("NotArbiter()"));
        escrow.resolveDispute(id, 5_000);

        vm.prank(arbiter);
        vm.expectRevert(abi.encodeWithSignature("ShareOutOfRange(uint16)", uint16(10_001)));
        escrow.resolveDispute(id, 10_001);
    }

    function test_resolve_requiresDispute() public {
        uint256 id = _throughSubmit(1_000_000);
        vm.prank(arbiter);
        vm.expectRevert(abi.encodeWithSignature("InvalidStatus(uint8)", uint8(SICEscrow.Status.Submitted)));
        escrow.resolveDispute(id, 0);
    }

    function test_ownerCannotResolveDisputeOrSeize() public {
        uint256 id = _throughSubmit(1_000_000);
        vm.prank(poster);
        escrow.disputeTask(id, keccak256("reason"));

        vm.expectRevert(abi.encodeWithSignature("NotArbiter()"));
        escrow.resolveDispute(id, 10_000);

        vm.prank(poster);
        vm.expectRevert(abi.encodeWithSignature("NotArbiter()"));
        escrow.resolveDispute(id, 0);

        (bool sweepOk,) = address(escrow).call(abi.encodeWithSignature("sweep(address)", address(usdc)));
        (bool arbOk,) = address(escrow).call(abi.encodeWithSignature("setArbiter(address)", poster));
        assertFalse(sweepOk);
        assertFalse(arbOk);
        assertEq(escrow.totalEscrowed(), 1_000_000);
        assertEq(escrow.arbiter(), arbiter);

        vm.prank(arbiter);
        escrow.resolveDispute(id, 0);
        assertEq(escrow.totalEscrowed(), 0);
        assertEq(usdc.balanceOf(treasury), 0);
    }

    function test_access_claimSubmitAccept() public {
        uint256 id = _post(1_000_000);

        vm.prank(poster);
        vm.expectRevert(abi.encodeWithSignature("PosterCannotWork()"));
        escrow.claimTask(id);

        vm.prank(worker);
        escrow.claimTask(id);

        vm.prank(makeAddr("other"));
        vm.expectRevert(abi.encodeWithSignature("InvalidStatus(uint8)", uint8(SICEscrow.Status.Assigned)));
        escrow.claimTask(id);

        vm.prank(poster);
        vm.expectRevert(abi.encodeWithSignature("NotWorker()"));
        escrow.submitResult(id, keccak256("r"));

        vm.prank(worker);
        escrow.submitResult(id, keccak256("r"));

        vm.prank(worker);
        vm.expectRevert(abi.encodeWithSignature("NotPoster()"));
        escrow.acceptTask(id);

        vm.prank(poster);
        escrow.acceptTask(id);

        vm.prank(poster);
        vm.expectRevert(abi.encodeWithSignature("InvalidStatus(uint8)", uint8(SICEscrow.Status.Accepted)));
        escrow.acceptTask(id);
    }

    function test_admin_onlyOwner() public {
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSignature("OwnableUnauthorizedAccount(address)", stranger));
        escrow.setFeeBps(1);

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSignature("OwnableUnauthorizedAccount(address)", stranger));
        escrow.setFeeRecipient(stranger);

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSignature("OwnableUnauthorizedAccount(address)", stranger));
        escrow.setNewTasksPaused(true);

        vm.expectRevert(abi.encodeWithSignature("ZeroAddress()"));
        escrow.setFeeRecipient(address(0));

        vm.expectRevert(abi.encodeWithSignature("FeeRecipientIsEscrow()"));
        escrow.setFeeRecipient(address(escrow));

        address next = makeAddr("nextOwner");
        escrow.transferOwnership(next);
        vm.expectRevert(abi.encodeWithSignature("OwnableUnauthorizedAccount(address)", address(this)));
        escrow.setFeeBps(1);

        vm.prank(next);
        escrow.setFeeBps(1);
        assertEq(escrow.feeBps(), 1);
        assertEq(escrow.owner(), next);
    }

    function test_assignWorker_directHire() public {
        uint256 id = _post(1_000_000);

        vm.prank(worker);
        vm.expectRevert(abi.encodeWithSignature("NotPoster()"));
        escrow.assignWorker(id, worker);

        vm.prank(poster);
        vm.expectRevert(abi.encodeWithSignature("PosterCannotWork()"));
        escrow.assignWorker(id, poster);

        vm.prank(poster);
        vm.expectRevert(abi.encodeWithSignature("ZeroAddress()"));
        escrow.assignWorker(id, address(0));

        vm.prank(poster);
        escrow.assignWorker(id, worker);
        assertEq(escrow.getTask(id).worker, worker);
        assertEq(uint8(_status(id)), uint8(SICEscrow.Status.Assigned));

        vm.prank(makeAddr("other"));
        vm.expectRevert(abi.encodeWithSignature("InvalidStatus(uint8)", uint8(SICEscrow.Status.Assigned)));
        escrow.claimTask(id);

        _submit(id);
        vm.prank(poster);
        escrow.acceptTask(id);
        assertEq(usdc.balanceOf(worker), 995_000);
        assertEq(usdc.balanceOf(treasury), 5_000);
    }

    function test_pause_blocksNewTasks_allowsSettlementAndRefund() public {
        uint256 amount = 1_000_000;
        uint256 toAccept = _throughSubmit(amount);
        uint256 toRefund = _post(amount);
        uint256 toCancel = _post(amount);

        vm.expectEmit(false, false, false, true, address(escrow));
        emit NewTasksPauseUpdated(true);
        escrow.setNewTasksPaused(true);

        vm.prank(poster);
        vm.expectRevert(abi.encodeWithSignature("NewTasksPaused()"));
        escrow.postTask(amount, uint64(block.timestamp + 1 days), keccak256("paused"));

        vm.prank(worker);
        escrow.claimTask(toRefund);

        uint256 workerBefore = usdc.balanceOf(worker);
        uint256 treasuryBefore = usdc.balanceOf(treasury);
        vm.prank(poster);
        escrow.acceptTask(toAccept);
        assertEq(usdc.balanceOf(worker) - workerBefore, 995_000);
        assertEq(usdc.balanceOf(treasury) - treasuryBefore, 5_000);

        vm.prank(poster);
        escrow.cancelTask(toCancel);
        assertEq(uint8(_status(toCancel)), uint8(SICEscrow.Status.Cancelled));

        vm.warp(uint256(escrow.getTask(toRefund).deadline) + 1);
        escrow.refundTask(toRefund);
        assertEq(usdc.balanceOf(treasury), treasuryBefore + 5_000);
        assertEq(escrow.totalEscrowed(), 0);
        assertEq(uint8(_status(toRefund)), uint8(SICEscrow.Status.Refunded));

        escrow.setNewTasksPaused(false);
        uint256 id = _post(amount);
        assertEq(uint8(_status(id)), uint8(SICEscrow.Status.Open));
    }

    function test_finalize_afterReviewWindow_chargesFee() public {
        uint256 amount = 1_000_000;
        uint256 posterBefore = usdc.balanceOf(poster);
        uint256 id = _throughSubmit(amount);
        uint64 submittedAt = escrow.getTask(id).submittedAt;

        vm.warp(uint256(submittedAt) + escrow.reviewWindow());
        vm.prank(poster);
        vm.expectRevert(abi.encodeWithSignature("ReviewWindowElapsed()"));
        escrow.disputeTask(id, keccak256("late"));

        vm.prank(stranger);
        escrow.finalizeTask(id);

        assertEq(usdc.balanceOf(worker), 995_000);
        assertEq(usdc.balanceOf(treasury), 5_000);
        assertEq(usdc.balanceOf(poster), posterBefore - amount);
        assertEq(uint8(_status(id)), uint8(SICEscrow.Status.Accepted));
    }

    function test_dispute_duringWindow_blocksFinalize() public {
        uint256 id = _throughSubmit(1_000_000);
        vm.expectRevert(abi.encodeWithSignature("ReviewWindowNotElapsed()"));
        escrow.finalizeTask(id);

        uint64 submittedAt = escrow.getTask(id).submittedAt;
        vm.warp(uint256(submittedAt) + escrow.reviewWindow() - 1);

        vm.prank(poster);
        escrow.disputeTask(id, keccak256("in time"));

        vm.expectRevert(abi.encodeWithSignature("InvalidStatus(uint8)", uint8(SICEscrow.Status.Disputed)));
        escrow.finalizeTask(id);

        vm.prank(arbiter);
        escrow.resolveDispute(id, 0);
        assertEq(usdc.balanceOf(treasury), 0);
    }

    function test_twoTasks_doNotShareFunds() public {
        uint256 first = _throughSubmit(1_000_000);
        uint256 second = _post(400_000);

        vm.prank(poster);
        escrow.acceptTask(first);
        assertEq(escrow.totalEscrowed(), 400_000);
        assertEq(usdc.balanceOf(address(escrow)), 400_000);

        vm.prank(poster);
        escrow.cancelTask(second);
        assertEq(escrow.totalEscrowed(), 0);
        assertEq(usdc.balanceOf(address(escrow)), 0);
        assertEq(usdc.balanceOf(worker), 995_000);
        assertEq(usdc.balanceOf(treasury), 5_000);
    }

    function test_strayTokens_areNotSweptOnRefund() public {
        uint256 amount = 1_000_000;
        uint256 id = _post(amount);
        usdc.mint(address(escrow), 7);
        assertEq(usdc.balanceOf(address(escrow)), amount + 7);
        assertEq(escrow.totalEscrowed(), amount);

        vm.warp(uint256(escrow.getTask(id).deadline) + 1);
        uint256 posterBefore = usdc.balanceOf(poster);
        escrow.refundTask(id);

        assertEq(usdc.balanceOf(poster), posterBefore + amount);
        assertEq(usdc.balanceOf(address(escrow)), 7);
        assertEq(escrow.totalEscrowed(), 0);
        assertEq(usdc.balanceOf(treasury), 0);
    }

    function test_post_rejectsBadInputs() public {
        vm.prank(poster);
        vm.expectRevert(abi.encodeWithSignature("ZeroAmount()"));
        escrow.postTask(0, uint64(block.timestamp + 1 days), keccak256("s"));

        vm.prank(poster);
        vm.expectRevert(abi.encodeWithSignature("DeadlineNotFuture()"));
        escrow.postTask(1, uint64(block.timestamp), keccak256("s"));

        vm.prank(poster);
        vm.expectRevert(abi.encodeWithSignature("EmptyHash()"));
        escrow.postTask(1, uint64(block.timestamp + 1 days), bytes32(0));

        vm.expectRevert(abi.encodeWithSignature("TaskNotFound(uint256)", uint256(0)));
        escrow.getTask(0);

        vm.expectRevert(abi.encodeWithSignature("TaskNotFound(uint256)", uint256(999)));
        escrow.getTask(999);
    }

    function test_submit_rejectsEmptyHashAndStrangers() public {
        uint256 id = _post(1_000_000);
        _claim(id);

        vm.prank(poster);
        vm.expectRevert(abi.encodeWithSignature("NotWorker()"));
        escrow.submitResult(id, keccak256("no"));

        vm.prank(worker);
        vm.expectRevert(abi.encodeWithSignature("EmptyHash()"));
        escrow.submitResult(id, bytes32(0));
    }

    function test_taskCap_exactCeilingSettles_aboveCeilingReverts() public {
        uint256 amount = escrow.ABSOLUTE_MAX_TASK_AMOUNT();
        uint256 posterBefore = usdc.balanceOf(poster);
        uint256 id = _post(amount);
        assertEq(usdc.balanceOf(address(escrow)), amount);
        assertEq(escrow.totalEscrowed(), amount);

        vm.prank(poster);
        escrow.cancelTask(id);
        assertEq(usdc.balanceOf(poster), posterBefore);
        assertEq(usdc.balanceOf(treasury), 0);
        assertEq(escrow.totalEscrowed(), 0);

        uint256 tooBig = amount + 1;
        vm.prank(poster);
        vm.expectRevert(abi.encodeWithSignature("AmountExceedsTaskCap(uint256,uint256)", tooBig, amount));
        escrow.postTask(tooBig, uint64(block.timestamp + 1 days), keccak256("too-big"));
    }

    function test_tvlCap_blocksTheTaskThatWouldExceedIt() public {
        escrow.setMaxTaskAmount(100e6);
        uint256 id = _post(100e6);
        assertEq(escrow.totalEscrowed(), 100e6);

        for (uint256 i; i < 9; ++i) {
            _post(100e6);
        }
        assertEq(escrow.totalEscrowed(), 1_000e6);
        assertEq(usdc.balanceOf(address(escrow)), escrow.totalEscrowed());

        vm.prank(poster);
        vm.expectRevert(
            abi.encodeWithSignature("AmountExceedsTvlCap(uint256,uint256)", uint256(1_000e6 + 1), uint256(1_000e6))
        );
        escrow.postTask(1, uint64(block.timestamp + 1 days), keccak256("over-tvl"));

        vm.prank(poster);
        escrow.cancelTask(id);
        assertEq(escrow.totalEscrowed(), 900e6);
        _post(100e6);
        assertEq(escrow.totalEscrowed(), 1_000e6);
    }

    function test_ownerCannotRaiseCapsAboveHardCeiling() public {
        uint256 taskCeiling = escrow.ABSOLUTE_MAX_TASK_AMOUNT();
        uint256 tvlCeiling = escrow.ABSOLUTE_MAX_TVL();

        vm.expectRevert(abi.encodeWithSignature("TaskCapOutOfRange(uint256,uint256)", taskCeiling + 1, taskCeiling));
        escrow.setMaxTaskAmount(taskCeiling + 1);

        vm.expectRevert(abi.encodeWithSignature("TvlCapOutOfRange(uint256,uint256)", tvlCeiling + 1, tvlCeiling));
        escrow.setMaxTotalEscrowed(tvlCeiling + 1);

        vm.expectRevert(abi.encodeWithSignature("TaskCapOutOfRange(uint256,uint256)", uint256(0), taskCeiling));
        escrow.setMaxTaskAmount(0);

        escrow.setMaxTaskAmount(50e6);
        assertEq(escrow.maxTaskAmount(), 50e6);
        escrow.setMaxTotalEscrowed(60e6);
        assertEq(escrow.maxTotalEscrowed(), 60e6);

        vm.expectRevert(abi.encodeWithSignature("TaskCapExceedsTvl(uint256,uint256)", uint256(80e6), uint256(60e6)));
        escrow.setMaxTaskAmount(80e6);

        _post(40e6);
        vm.expectRevert(abi.encodeWithSignature("TvlCapBelowLiability(uint256,uint256)", uint256(30e6), uint256(40e6)));
        escrow.setMaxTotalEscrowed(30e6);

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSignature("OwnableUnauthorizedAccount(address)", stranger));
        escrow.setMaxTaskAmount(10e6);
    }

    function test_postAndAssign_cannotBeFrontRun() public {
        uint256 posterBefore = usdc.balanceOf(poster);
        vm.prank(poster);
        uint256 id = escrow.postAndAssign(1_000_000, uint64(block.timestamp + 1 days), keccak256("hire"), worker);
        assertEq(uint8(_status(id)), uint8(SICEscrow.Status.Assigned));
        assertEq(escrow.getTask(id).worker, worker);
        assertEq(usdc.balanceOf(address(escrow)), escrow.totalEscrowed());

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSignature("InvalidStatus(uint8)", uint8(SICEscrow.Status.Assigned)));
        escrow.claimTask(id);

        vm.prank(poster);
        vm.expectRevert(abi.encodeWithSignature("PosterCannotWork()"));
        escrow.postAndAssign(1_000_000, uint64(block.timestamp + 1 days), keccak256("self"), poster);

        assertEq(usdc.balanceOf(poster), posterBefore - 1_000_000);
        assertEq(escrow.totalEscrowed(), 1_000_000);
    }

    function test_shortTransfer_revertsAndKeepsLiability() public {
        ShortTransferToken skewed = new ShortTransferToken();
        SICEscrow broken = new SICEscrow(address(skewed), treasury, arbiter, 50, REVIEW_WINDOW, false);
        skewed.mint(poster, 10_000_000);
        vm.prank(poster);
        skewed.approve(address(broken), type(uint256).max);

        uint256 amount = 1_000_000;
        vm.prank(poster);
        vm.expectRevert(abi.encodeWithSignature("AmountNotReceived(uint256,uint256)", amount - (amount / 100), amount));
        broken.postTask(amount, uint64(block.timestamp + 1 days), keccak256("skew"));

        assertEq(broken.totalEscrowed(), 0);
        assertEq(broken.nextTaskId(), 1);
        assertEq(skewed.balanceOf(poster), 10_000_000);
    }

    function test_safeTransfer_revertsWhenTokenReturnsFalse() public {
        FalseReturnToken bad = new FalseReturnToken();
        SICEscrow broken = new SICEscrow(address(bad), treasury, arbiter, 50, REVIEW_WINDOW, false);
        vm.expectRevert(abi.encodeWithSignature("SafeERC20FailedOperation(address)", address(bad)));
        broken.postTask(1, uint64(block.timestamp + 1 days), keccak256("spec"));
    }

    function test_rejectsEth() public {
        vm.deal(address(this), 1 ether);
        vm.expectRevert(abi.encodeWithSignature("EthNotAccepted()"));
        this.forwardEth{value: 1 ether}();
    }

    function forwardEth() external payable {
        (bool ok, bytes memory ret) = address(escrow).call{value: msg.value}("");
        if (!ok) {
            assembly {
                revert(add(ret, 32), mload(ret))
            }
        }
    }

    function testFuzz_acceptConservesFunds(uint96 rawAmount, uint16 rawFee) public {
        uint256 amount = bound(uint256(rawAmount), 1, escrow.maxTaskAmount());
        uint16 feeBps = uint16(bound(uint256(rawFee), 0, 99));
        escrow.setFeeBps(feeBps);
        usdc.mint(poster, amount);

        uint256 posterBefore = usdc.balanceOf(poster);
        uint256 workerBefore = usdc.balanceOf(worker);
        uint256 treasuryBefore = usdc.balanceOf(treasury);
        uint256 escrowBefore = usdc.balanceOf(address(escrow));

        uint256 id = _throughSubmit(amount);
        (uint256 previewNet, uint256 previewFee, uint256 previewRefund) = escrow.previewRelease(id);

        vm.prank(poster);
        escrow.acceptTask(id);

        uint256 fee = (amount * uint256(feeBps)) / 10_000;
        uint256 workerNet = amount - fee;

        assertEq(previewFee, fee);
        assertEq(previewNet, workerNet);
        assertEq(previewRefund, 0);
        assertEq(usdc.balanceOf(poster), posterBefore - amount);
        assertEq(usdc.balanceOf(worker), workerBefore + workerNet);
        assertEq(usdc.balanceOf(treasury), treasuryBefore + fee);
        assertEq(usdc.balanceOf(address(escrow)), escrowBefore);
        assertEq(escrow.totalEscrowed(), 0);
        assertEq(uint8(_status(id)), uint8(SICEscrow.Status.Accepted));
        assertLe(fee * 10_000, amount * uint256(feeBps));
        assertEq(workerNet + fee, amount);
    }

    function testFuzz_refundChargesNoFee(uint96 rawAmount, bool claimFirst) public {
        uint256 amount = bound(uint256(rawAmount), 1, escrow.maxTaskAmount());
        usdc.mint(poster, amount);

        uint256 posterBefore = usdc.balanceOf(poster);
        uint256 treasuryBefore = usdc.balanceOf(treasury);
        uint256 workerBefore = usdc.balanceOf(worker);

        uint256 id = _post(amount);
        if (claimFirst) _claim(id);
        vm.warp(uint256(escrow.getTask(id).deadline) + 1);
        escrow.refundTask(id);

        assertEq(usdc.balanceOf(poster), posterBefore);
        assertEq(usdc.balanceOf(treasury), treasuryBefore);
        assertEq(usdc.balanceOf(worker), workerBefore);
        assertEq(usdc.balanceOf(address(escrow)), 0);
        assertEq(escrow.totalEscrowed(), 0);
        assertEq(uint8(_status(id)), uint8(SICEscrow.Status.Refunded));
    }

    function testFuzz_disputeConservesFunds(uint96 rawAmount, uint16 rawFee, uint16 rawShare) public {
        uint256 amount = bound(uint256(rawAmount), 1, escrow.maxTaskAmount());
        uint16 feeBps = uint16(bound(uint256(rawFee), 0, 99));
        uint16 shareBps = uint16(bound(uint256(rawShare), 0, 10_000));

        escrow.setFeeBps(feeBps);
        usdc.mint(poster, amount);

        uint256 posterBefore = usdc.balanceOf(poster);
        uint256 workerBefore = usdc.balanceOf(worker);
        uint256 treasuryBefore = usdc.balanceOf(treasury);
        uint256 escrowBefore = usdc.balanceOf(address(escrow));
        uint256 sumBefore = posterBefore + workerBefore + treasuryBefore + escrowBefore;

        uint256 id = _throughSubmit(amount);
        vm.prank(poster);
        escrow.disputeTask(id, keccak256("fuzz"));

        (uint256 previewNet, uint256 previewFee, uint256 previewRefund, uint256 previewGross) =
            escrow.previewResolve(id, shareBps);

        vm.prank(arbiter);
        escrow.resolveDispute(id, shareBps);

        uint256 workerGross = (amount * uint256(shareBps)) / 10_000;
        uint256 fee = (workerGross * uint256(feeBps)) / 10_000;
        uint256 workerNet = workerGross - fee;
        uint256 posterRefund = amount - workerGross;

        assertEq(previewGross, workerGross);
        assertEq(previewFee, fee);
        assertEq(previewNet, workerNet);
        assertEq(previewRefund, posterRefund);
        assertEq(usdc.balanceOf(poster), posterBefore - amount + posterRefund);
        assertEq(usdc.balanceOf(worker), workerBefore + workerNet);
        assertEq(usdc.balanceOf(treasury), treasuryBefore + fee);
        assertEq(usdc.balanceOf(address(escrow)), escrowBefore);
        assertEq(
            usdc.balanceOf(poster) + usdc.balanceOf(worker) + usdc.balanceOf(treasury)
                + usdc.balanceOf(address(escrow)),
            sumBefore
        );
        assertEq(escrow.totalEscrowed(), 0);
        assertEq(workerNet + fee + posterRefund, amount);

        if (workerGross == 0) {
            assertEq(fee, 0);
            assertEq(usdc.balanceOf(poster), posterBefore);
            assertEq(uint8(_status(id)), uint8(SICEscrow.Status.Refunded));
        } else if (workerGross == amount) {
            assertEq(uint8(_status(id)), uint8(SICEscrow.Status.Accepted));
        } else {
            assertEq(uint8(_status(id)), uint8(SICEscrow.Status.Resolved));
        }
    }

    function _assertSettlement(uint256 amount, uint16 bps, uint256 expectedFee) internal {
        escrow.setFeeBps(bps);
        usdc.mint(poster, amount);

        (uint256 quotedFee, uint256 quotedNet) = escrow.quoteFee(amount);
        assertEq(quotedFee, expectedFee, "quote fee");
        assertEq(quotedNet, amount - expectedFee, "quote net");

        uint256 posterBefore = usdc.balanceOf(poster);
        uint256 workerBefore = usdc.balanceOf(worker);
        uint256 treasuryBefore = usdc.balanceOf(treasury);

        uint256 id = _throughSubmit(amount);
        (uint256 previewNet, uint256 previewFee, uint256 previewRefund) = escrow.previewRelease(id);
        assertEq(previewFee, expectedFee, "preview fee");
        assertEq(previewNet, amount - expectedFee, "preview net");
        assertEq(previewRefund, 0, "preview refund");
        assertEq(escrow.getTask(id).feeBpsSnapshot, bps);

        vm.prank(poster);
        escrow.acceptTask(id);

        assertEq(usdc.balanceOf(poster), posterBefore - amount, "poster");
        assertEq(usdc.balanceOf(worker), workerBefore + (amount - expectedFee), "worker");
        assertEq(usdc.balanceOf(treasury), treasuryBefore + expectedFee, "treasury");
        assertEq(usdc.balanceOf(address(escrow)), 0, "escrow balance");
        assertEq(escrow.totalEscrowed(), 0, "liability");
    }

    function _post(uint256 amount) internal returns (uint256 id) {
        vm.prank(poster);
        id = escrow.postTask(amount, uint64(block.timestamp + 7 days), keccak256("spec"));
    }

    function _claim(uint256 id) internal {
        vm.prank(worker);
        escrow.claimTask(id);
    }

    function _submit(uint256 id) internal {
        vm.prank(worker);
        escrow.submitResult(id, keccak256("result"));
    }

    function _throughSubmit(uint256 amount) internal returns (uint256 id) {
        id = _post(amount);
        _claim(id);
        _submit(id);
    }

    function _status(uint256 id) internal view returns (SICEscrow.Status) {
        return escrow.getTask(id).status;
    }
}
