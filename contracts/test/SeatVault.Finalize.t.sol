// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {SeatLockBase} from "./SeatLock.Base.t.sol";
import {SeatVault, PayoutMode} from "../SeatVault.sol";

contract SeatVaultFinalizeTest is SeatLockBase {
    function setUp() public override {
        super.setUp();
        _newVault(PayoutMode.OrganizerCover, 10);
    }

    function _receiptTs(uint256 idx, uint64 ts) internal {
        bytes memory sig = _sign(signerPk, users[idx], ts);
        vm.prank(users[idx]);
        vault.claimWithReceipt(ts, sig);
    }

    // ---- EIP-712 ----

    function test_Digest_MatchesEip712Spec() public view {
        bytes32 domain = keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256("SeatLock"), keccak256("1"), block.chainid, address(vault)
            )
        );
        bytes32 sh = keccak256(abi.encode(keccak256("CheckIn(address attendee,uint64 checkedInAt)"), users[0], START_AT));
        assertEq(vault.checkInDigest(users[0], START_AT), keccak256(abi.encodePacked("\x19\x01", domain, sh)));
        assertEq(vault.CHECKIN_TYPEHASH(), keccak256("CheckIn(address attendee,uint64 checkedInAt)"));
    }

    // ---- finalize ----

    function test_Finalize_HappyPathSetsStateAndEmits() public {
        _regN(4);
        vm.warp(END_AT + 1);
        (bytes32 root,) = _merkle(_leaves(2), 0);
        vm.expectEmit(false, false, false, true, address(vault));
        emit SeatVault.Finalized(root, 2, 4);
        vm.prank(organizer);
        vault.finalize(root, 2);
        assertTrue(vault.finalized());
        assertEq(vault.merkleRoot(), root);
        assertEq(vault.declaredAttended(), 2);
        assertEq(vault.registeredAtFinalize(), 4);
        assertEq(vault.finalizedAt(), END_AT + 1);
        assertEq(uint8(vault.phase()), uint8(SeatVault.Phase.Finalized));
    }

    function test_Finalize_OnlyOrganizer() public {
        _regN(2);
        vm.warp(END_AT + 1);
        vm.prank(stranger);
        vm.expectRevert(SeatVault.Unauthorized.selector);
        vault.finalize(bytes32(uint256(1)), 1);
    }

    function test_Finalize_TimingWindow() public {
        _regN(2);
        vm.warp(END_AT);
        vm.prank(organizer);
        vm.expectRevert(SeatVault.FinalizationUnavailable.selector);
        vault.finalize(bytes32(uint256(1)), 1);
        vm.warp(END_AT + 48 hours + 1);
        vm.prank(organizer);
        vm.expectRevert(SeatVault.FinalizationUnavailable.selector);
        vault.finalize(bytes32(uint256(1)), 1);
        vm.warp(END_AT + 48 hours); // exact end of grace is still allowed
        vm.prank(organizer);
        vault.finalize(bytes32(uint256(1)), 1);
    }

    function test_Finalize_RevertsBadAttendedCount() public {
        _regN(2);
        vm.warp(END_AT + 1);
        vm.prank(organizer);
        vm.expectRevert(SeatVault.InvalidAttendedCount.selector);
        vault.finalize(bytes32(uint256(1)), 0);
        vm.prank(organizer);
        vm.expectRevert(SeatVault.InvalidAttendedCount.selector);
        vault.finalize(bytes32(uint256(1)), 3);
    }

    function test_Finalize_RevertsTwiceAndBlocksRegistration() public {
        _regN(2);
        _finalizeListed(1, 1);
        vm.prank(organizer);
        vm.expectRevert(SeatVault.FinalizationUnavailable.selector);
        vault.finalize(bytes32(uint256(1)), 1);
        vm.prank(users[5]);
        vm.expectRevert(SeatVault.EventUnavailable.selector);
        vault.register();
    }

    // ---- merkle claim ----

    function test_Claim_RefundsDepositWithProof() public {
        _regN(4);
        _finalizeListed(2, 2);
        vm.expectEmit(true, false, false, true, address(vault));
        emit SeatVault.Claimed(users[0], false);
        _claim(2, 0);
        _claim(2, 1);
        assertEq(usdc.balanceOf(users[0]), MINT);
        assertEq(usdc.balanceOf(users[1]), MINT);
        assertEq(uint8(_status(users[0])), uint8(SeatVault.Status.Claimed));
        assertEq(vault.merkleClaims(), 2);
        assertEq(usdc.balanceOf(address(vault)), 2 * uint256(DEP));
    }

    function test_Claim_RevertsBeforeFinalize() public {
        _regN(2);
        vm.prank(users[0]);
        vm.expectRevert(SeatVault.NotFinalized.selector);
        vault.claim(new bytes32[](0));
    }

    function test_Claim_RevertsInvalidProofAndUnlistedUser() public {
        _regN(4);
        _finalizeListed(2, 2);
        bytes32[] memory p = _proof(2, 0);
        vm.prank(users[2]); // registered but not in tree
        vm.expectRevert(SeatVault.InvalidProof.selector);
        vault.claim(p);
        vm.prank(users[1]); // proof belongs to users[0]
        vm.expectRevert(SeatVault.InvalidProof.selector);
        vault.claim(p);
    }

    function test_Claim_RevertsDoubleClaimAndUnregistered() public {
        _regN(2);
        _finalizeListed(2, 2);
        _claim(2, 0);
        bytes32[] memory p = _proof(2, 0);
        vm.prank(users[0]);
        vm.expectRevert(SeatVault.InvalidSeatStatus.selector);
        vault.claim(p);
        vm.prank(stranger);
        vm.expectRevert(SeatVault.InvalidSeatStatus.selector);
        vault.claim(p);
    }

    function test_Claim_MerkleClaimsLimitedToDeclaredAttended() public {
        _regN(4);
        _finalizeListed(3, 2); // tree lists 3, organizer declared only 2
        _claim(3, 0);
        _claim(3, 1);
        bytes32[] memory p = _proof(3, 2);
        vm.prank(users[2]);
        vm.expectRevert(SeatVault.MerkleClaimLimitReached.selector);
        vault.claim(p);
        assertEq(vault.merkleClaims(), 2);
    }

    function test_Claim_StillWorksAfterSettlement() public {
        _regN(4);
        _finalizeListed(2, 2);
        _claim(2, 0);
        _toSettle();
        vault.settle();
        _claim(2, 1);
        assertEq(usdc.balanceOf(users[1]), MINT);
    }

    // ---- receipts ----

    function test_Receipt_ValidRefundsAndCounts() public {
        _regN(4);
        _finalizeListed(2, 2);
        bytes memory sig = _sign(signerPk, users[3], START_AT);
        vm.expectEmit(true, false, false, true, address(vault));
        emit SeatVault.Claimed(users[3], true);
        vm.prank(users[3]);
        vault.claimWithReceipt(START_AT, sig);
        assertEq(usdc.balanceOf(users[3]), MINT);
        assertEq(vault.receiptClaims(), 1);
        assertTrue(vault.claimedViaReceipt(users[3]));
        assertEq(uint8(_status(users[3])), uint8(SeatVault.Status.Claimed));
        // cannot claim twice
        vm.prank(users[3]);
        vm.expectRevert(SeatVault.InvalidSeatStatus.selector);
        vault.claimWithReceipt(START_AT, sig);
    }

    function test_Receipt_RevertsBeforeFinalize() public {
        _regN(2);
        bytes memory sig = _sign(signerPk, users[0], START_AT);
        vm.prank(users[0]);
        vm.expectRevert(SeatVault.NotFinalized.selector);
        vault.claimWithReceipt(START_AT, sig);
    }

    function test_Receipt_OnlyDuring48hDisputeWindow() public {
        _regN(4);
        _finalizeListed(1, 1);
        uint256 f = vault.finalizedAt();
        bytes memory sig2 = _sign(signerPk, users[2], START_AT);
        bytes memory sig3 = _sign(signerPk, users[3], START_AT);

        vm.warp(f + 48 hours + 1);
        vm.prank(users[3]);
        vm.expectRevert(SeatVault.ReceiptWindowClosed.selector);
        vault.claimWithReceipt(START_AT, sig3);

        vm.warp(f + 48 hours); // exact endpoint allowed
        vm.prank(users[2]);
        vault.claimWithReceipt(START_AT, sig2);
        assertEq(vault.receiptClaims(), 1);
    }

    function test_Receipt_CheckedInWindowBounds() public {
        _regN(6);
        _finalizeListed(1, 1);
        uint64 lo = START_AT - 30 minutes;
        // too early (1s before the early check-in window)
        bytes memory early = _sign(signerPk, users[1], lo - 1);
        vm.prank(users[1]);
        vm.expectRevert(SeatVault.InvalidReceipt.selector);
        vault.claimWithReceipt(lo - 1, early);
        // too late (after endTime)
        bytes memory late = _sign(signerPk, users[2], END_AT + 1);
        vm.prank(users[2]);
        vm.expectRevert(SeatVault.InvalidReceipt.selector);
        vault.claimWithReceipt(END_AT + 1, late);
        // inclusive bounds are valid
        _receiptTs(3, lo);
        _receiptTs(4, END_AT);
        assertEq(vault.receiptClaims(), 2);
    }

    function test_Receipt_RevertsWrongSigner() public {
        _regN(3);
        _finalizeListed(1, 1);
        (, uint256 badPk) = makeAddrAndKey("rogue");
        bytes memory sig = _sign(badPk, users[2], START_AT);
        vm.prank(users[2]);
        vm.expectRevert(SeatVault.InvalidReceipt.selector);
        vault.claimWithReceipt(START_AT, sig);
        assertEq(uint8(_status(users[2])), uint8(SeatVault.Status.Registered));
    }

    function test_Receipt_RevertsWrongAttendeeOrWrongTimestamp() public {
        _regN(4);
        _finalizeListed(1, 1);
        bytes memory forTwo = _sign(signerPk, users[2], START_AT);
        vm.prank(users[3]); // someone else submits users[2]'s receipt
        vm.expectRevert(SeatVault.InvalidReceipt.selector);
        vault.claimWithReceipt(START_AT, forTwo);
        vm.prank(users[2]); // signed START_AT, submitted a different (valid-range) ts
        vm.expectRevert(SeatVault.InvalidReceipt.selector);
        vault.claimWithReceipt(START_AT + 1, forTwo);
        vm.prank(users[2]); // garbage signature
        vm.expectRevert();
        vault.claimWithReceipt(START_AT, hex"1234");
    }

    function test_Receipt_RevertsForUnregistered() public {
        _regN(2);
        _finalizeListed(1, 1);
        bytes memory sig = _sign(signerPk, stranger, START_AT);
        vm.prank(stranger);
        vm.expectRevert(SeatVault.InvalidSeatStatus.selector);
        vault.claimWithReceipt(START_AT, sig);
    }

    function test_Receipt_UsesRotatedSigner() public {
        (address ns, uint256 nsPk) = makeAddrAndKey("rotated");
        vm.prank(organizer);
        vault.setCheckinSigner(ns);
        _regN(3);
        _finalizeListed(1, 1);
        bytes memory oldSig = _sign(signerPk, users[1], START_AT);
        vm.prank(users[1]);
        vm.expectRevert(SeatVault.InvalidReceipt.selector);
        vault.claimWithReceipt(START_AT, oldSig);
        bytes memory newSig = _sign(nsPk, users[2], START_AT);
        vm.prank(users[2]);
        vault.claimWithReceipt(START_AT, newSig);
        assertEq(usdc.balanceOf(users[2]), MINT);
    }

    // ---- reconcileOverlap ----

    /// @dev 4 registered; tree lists users 0,1; declared 2; users[1] claims via receipt.
    function _overlapSetup() internal {
        _regN(4);
        _finalizeListed(2, 2);
        _receipt(1);
    }

    function test_Overlap_UnreconciledDoubleCountsAttendance() public {
        _overlapSetup();
        _claim(2, 0);
        _toSettle();
        vm.expectEmit(false, false, false, true, address(vault));
        emit SeatVault.Settled(1 * uint256(DEP), 5e6, 95e6, 0);
        vault.settle();
    }

    function test_Overlap_ReconcileFixesDoubleCount() public {
        _overlapSetup();
        assertEq(vault.receiptClaims(), 1);
        assertEq(vault.merkleClaims(), 0);

        bytes32[] memory p = _proof(2, 1);
        vm.expectEmit(true, false, false, false, address(vault));
        emit SeatVault.OverlapReconciled(users[1]);
        vm.prank(stranger); // anyone may call
        vault.reconcileOverlap(users[1], p);
        assertEq(vault.receiptClaims(), 0);
        assertEq(vault.merkleClaims(), 1);
        assertTrue(vault.overlapReconciled(users[1]));
        assertEq(uint8(_status(users[1])), uint8(SeatVault.Status.Claimed));

        // cannot reconcile twice, and cannot take a second deposit
        vm.expectRevert(SeatVault.InvalidSeatStatus.selector);
        vault.reconcileOverlap(users[1], p);
        vm.prank(users[1]);
        vm.expectRevert(SeatVault.InvalidSeatStatus.selector);
        vault.claim(p);

        _claim(2, 0);
        assertEq(vault.merkleClaims(), 2);
        _toSettle();
        // 4 registered - 2 attended = 2 slashed
        vm.expectEmit(false, false, false, true, address(vault));
        emit SeatVault.Settled(2 * uint256(DEP), 10e6, 190e6, 0);
        vault.settle();
        // exact accounting: vault holds 400 - 200 refunded = 200 == slashed
        assertEq(usdc.balanceOf(address(vault)), 200e6);
        assertEq(vault.pendingPayout(treasury) + vault.pendingPayout(organizer), 200e6);
    }

    function test_Overlap_ReconcileRevertCases() public {
        _regN(5);
        bytes32[] memory p1 = _proof(2, 1);
        vm.expectRevert(SeatVault.NotFinalized.selector);
        vault.reconcileOverlap(users[1], p1);

        _finalizeListed(2, 2);
        // not a receipt claimant (still Registered)
        vm.expectRevert(SeatVault.InvalidSeatStatus.selector);
        vault.reconcileOverlap(users[1], p1);
        // merkle-claimed user is not a receipt claimant
        _claim(2, 0);
        vm.expectRevert(SeatVault.InvalidSeatStatus.selector);
        vault.reconcileOverlap(users[0], _proof(2, 0));
        // receipt claimant not in tree -> invalid proof
        _receipt(4);
        vm.expectRevert(SeatVault.InvalidProof.selector);
        vault.reconcileOverlap(users[4], p1);
        // proof of someone else
        _receipt(1);
        vm.expectRevert(SeatVault.InvalidProof.selector);
        vault.reconcileOverlap(users[4], _proof(2, 1));
    }

    function test_Overlap_ReconcileRevertsWhenMerkleSlotsExhausted() public {
        _regN(4);
        _finalizeListed(3, 2); // tree lists 0,1,2; only 2 slots
        _claim(3, 0);
        _claim(3, 1);
        _receipt(2);
        bytes32[] memory p = _proof(3, 2);
        vm.expectRevert(SeatVault.MerkleClaimLimitReached.selector);
        vault.reconcileOverlap(users[2], p);
    }

    function test_Overlap_ReconcileRevertsAfterSettle() public {
        _overlapSetup();
        _toSettle();
        vault.settle();
        bytes32[] memory p = _proof(2, 1);
        vm.expectRevert(SeatVault.AlreadySettled.selector);
        vault.reconcileOverlap(users[1], p);
    }

    // ---- settle timing ----

    function test_Settle_CannotRunBeforeDisputePlusReconcileGrace() public {
        _regN(2);
        _finalizeListed(1, 1);
        uint256 f = vault.finalizedAt();
        vm.expectRevert(SeatVault.DisputeWindowOpen.selector);
        vault.settle();
        vm.warp(f + 48 hours + 1); // dispute window over, reconcile grace still running
        vm.expectRevert(SeatVault.DisputeWindowOpen.selector);
        vault.settle();
        vm.warp(f + 72 hours); // boundary is exclusive
        vm.expectRevert(SeatVault.DisputeWindowOpen.selector);
        vault.settle();
        vm.warp(f + 72 hours + 1);
        vault.settle();
        assertTrue(vault.settled());
        assertEq(uint8(vault.phase()), uint8(SeatVault.Phase.Settled));
    }

    function test_Settle_RevertsBeforeFinalizeAndTwice() public {
        _regN(2);
        vm.expectRevert(SeatVault.NotFinalized.selector);
        vault.settle();
        _finalizeListed(1, 1);
        _toSettle();
        vault.settle();
        vm.expectRevert(SeatVault.AlreadySettled.selector);
        vault.settle();
    }
}
