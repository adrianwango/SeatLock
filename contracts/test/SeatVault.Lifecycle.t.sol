// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {SeatLockBase} from "./SeatLock.Base.t.sol";
import {SeatVault, PayoutMode} from "../SeatVault.sol";

contract SeatVaultLifecycleTest is SeatLockBase {
    function setUp() public override {
        super.setUp();
        _newVault(PayoutMode.SplitAttendees, 3);
    }

    function _cancel(uint256 i) internal {
        vm.prank(users[i]);
        vault.cancel();
    }

    function _leave(uint256 i) internal {
        vm.prank(users[i]);
        vault.leaveWaitlist();
    }

    // ---- mock sanity ----

    function test_MockUsdc_HasDomainUsdcV2And6Decimals() public view {
        (, string memory name, string memory version,,,,) = usdc.eip712Domain();
        assertEq(name, "USDC");
        assertEq(version, "2");
        assertEq(usdc.decimals(), 6);
    }

    // ---- register ----

    function test_Register_HappyPath() public {
        vm.expectEmit(true, false, false, false, address(vault));
        emit SeatVault.Registered(users[0]);
        _reg(0);
        assertEq(uint8(_status(users[0])), uint8(SeatVault.Status.Registered));
        assertEq(vault.registeredCount(), 1);
        assertEq(usdc.balanceOf(address(vault)), DEP);
        assertEq(usdc.balanceOf(users[0]), MINT - DEP);
    }

    function test_Register_RevertsWhenAlreadyRegistered() public {
        _reg(0);
        vm.prank(users[0]);
        vm.expectRevert(SeatVault.InvalidSeatStatus.selector);
        vault.register();
    }

    function test_Register_AllowedUntilStartTimeExclusive() public {
        vm.warp(START_AT - 1);
        _reg(0);
        vm.warp(START_AT);
        vm.prank(users[1]);
        vm.expectRevert(SeatVault.EventUnavailable.selector);
        vault.register();
    }

    function test_Register_RevertsWithoutAllowance() public {
        vm.prank(stranger);
        vm.expectRevert();
        vault.register();
    }

    function test_Register_RevertsWhenFull() public {
        _regN(3);
        assertEq(vault.registeredCount(), 3);
        vm.prank(users[3]);
        vm.expectRevert(SeatVault.SeatsFull.selector);
        vault.register();
    }

    // ---- registerWithPermit ----

    function _permitUser() internal returns (address p, uint256 pk) {
        (p, pk) = makeAddrAndKey("permitUser");
        usdc.mint(p, MINT);
    }

    function test_RegisterWithPermit_HappyPath() public {
        (address p, uint256 pk) = _permitUser();
        uint256 dl = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _permit(pk, p, address(vault), DEP, dl);
        vm.expectEmit(true, false, false, false, address(vault));
        emit SeatVault.Registered(p);
        vm.prank(p);
        vault.registerWithPermit(dl, v, r, s);
        assertEq(uint8(_status(p)), uint8(SeatVault.Status.Registered));
        assertEq(usdc.balanceOf(address(vault)), DEP);
        assertEq(usdc.balanceOf(p), MINT - DEP);
        assertEq(usdc.allowance(p, address(vault)), 0);
    }

    function test_RegisterWithPermit_ToleratesFrontRunPermit() public {
        (address p, uint256 pk) = _permitUser();
        uint256 dl = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _permit(pk, p, address(vault), DEP, dl);
        vm.prank(stranger);
        usdc.permit(p, address(vault), DEP, dl, v, r, s); // front-run consumes the nonce
        vm.prank(p);
        vault.registerWithPermit(dl, v, r, s);
        assertEq(uint8(_status(p)), uint8(SeatVault.Status.Registered));
    }

    function test_RegisterWithPermit_RevertsOnBadPermitWithoutAllowance() public {
        (address p,) = _permitUser();
        (, uint256 otherPk) = makeAddrAndKey("otherSigner");
        uint256 dl = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _permit(otherPk, p, address(vault), DEP, dl);
        vm.prank(p);
        vm.expectRevert();
        vault.registerWithPermit(dl, v, r, s);
        assertEq(uint8(_status(p)), uint8(SeatVault.Status.None));
    }

    function test_RegisterWithPermit_RevertsOnExpiredPermitWithoutAllowance() public {
        (address p, uint256 pk) = _permitUser();
        uint256 dl = block.timestamp + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _permit(pk, p, address(vault), DEP, dl);
        vm.warp(dl + 1);
        vm.prank(p);
        vm.expectRevert();
        vault.registerWithPermit(dl, v, r, s);
    }

    // ---- waitlist ----

    function test_Waitlist_RevertsWhenNotFull() public {
        _regN(2);
        vm.prank(users[5]);
        vm.expectRevert(SeatVault.SeatsNotFull.selector);
        vault.joinWaitlist();
    }

    function test_Waitlist_JoinBuildsLinkedListInOrder() public {
        _regN(3);
        vm.expectEmit(true, false, false, false, address(vault));
        emit SeatVault.Waitlisted(users[3]);
        _join(3);
        _join(4);
        _join(5);
        assertEq(vault.waitlistHead(), users[3]);
        assertEq(vault.waitlistTail(), users[5]);
        assertEq(vault.waitlistLength(), 3);
        assertEq(vault.seatOf(users[3]).prev, address(0));
        assertEq(vault.seatOf(users[3]).next, users[4]);
        assertEq(vault.seatOf(users[4]).prev, users[3]);
        assertEq(vault.seatOf(users[4]).next, users[5]);
        assertEq(vault.seatOf(users[5]).prev, users[4]);
        assertEq(vault.seatOf(users[5]).next, address(0));
        assertEq(uint8(_status(users[4])), uint8(SeatVault.Status.Waitlisted));
        assertEq(usdc.balanceOf(address(vault)), 6 * uint256(DEP));
    }

    function test_Waitlist_RevertsAfterCancelDeadline() public {
        _regN(3);
        vm.warp(CANCEL_AT);
        vm.prank(users[3]);
        vm.expectRevert(SeatVault.EventUnavailable.selector);
        vault.joinWaitlist();
    }

    function test_Waitlist_RevertsForRegisteredOrAlreadyWaitlisted() public {
        _regN(3);
        vm.prank(users[0]);
        vm.expectRevert(SeatVault.InvalidSeatStatus.selector);
        vault.joinWaitlist();
        _join(3);
        vm.prank(users[3]);
        vm.expectRevert(SeatVault.InvalidSeatStatus.selector);
        vault.joinWaitlist();
    }

    function test_LeaveWaitlist_MiddleRefundsAndRelinks() public {
        _regN(3);
        _join(3);
        _join(4);
        _join(5);
        vm.expectEmit(true, false, false, false, address(vault));
        emit SeatVault.LeftWaitlist(users[4]);
        _leave(4);
        assertEq(usdc.balanceOf(users[4]), MINT);
        assertEq(uint8(_status(users[4])), uint8(SeatVault.Status.Cancelled));
        assertEq(vault.seatOf(users[3]).next, users[5]);
        assertEq(vault.seatOf(users[5]).prev, users[3]);
        assertEq(vault.seatOf(users[4]).prev, address(0));
        assertEq(vault.seatOf(users[4]).next, address(0));
        assertEq(vault.waitlistLength(), 2);
        assertEq(vault.waitlistHead(), users[3]);
        assertEq(vault.waitlistTail(), users[5]);
    }

    function test_LeaveWaitlist_HeadTailAndOnly() public {
        _regN(3);
        _join(3);
        _join(4);
        _join(5);
        _leave(3);
        assertEq(vault.waitlistHead(), users[4]);
        assertEq(vault.seatOf(users[4]).prev, address(0));
        _leave(5);
        assertEq(vault.waitlistTail(), users[4]);
        assertEq(vault.seatOf(users[4]).next, address(0));
        _leave(4);
        assertEq(vault.waitlistHead(), address(0));
        assertEq(vault.waitlistTail(), address(0));
        assertEq(vault.waitlistLength(), 0);
        assertEq(usdc.balanceOf(address(vault)), 3 * uint256(DEP));
    }

    function test_LeaveWaitlist_RevertsIfNotWaitlisted() public {
        _reg(0);
        vm.prank(users[0]);
        vm.expectRevert(SeatVault.InvalidSeatStatus.selector);
        vault.leaveWaitlist();
        vm.prank(stranger);
        vm.expectRevert(SeatVault.InvalidSeatStatus.selector);
        vault.leaveWaitlist();
    }

    function test_LeaveWaitlist_WorksAfterDeadlineAndCanRejoinBefore() public {
        _regN(3);
        _join(3);
        _leave(3);
        _join(3); // rejoin allowed (status Cancelled)
        vm.warp(END_AT + 10 days);
        _leave(3);
        assertEq(usdc.balanceOf(users[3]), MINT);
    }

    // ---- cancel & promotion ----

    function test_Cancel_RefundsFullBeforeDeadline() public {
        _reg(0);
        vm.expectEmit(true, false, false, false, address(vault));
        emit SeatVault.Cancelled(users[0]);
        _cancel(0);
        assertEq(usdc.balanceOf(users[0]), MINT);
        assertEq(usdc.balanceOf(address(vault)), 0);
        assertEq(vault.registeredCount(), 0);
        assertEq(uint8(_status(users[0])), uint8(SeatVault.Status.Cancelled));
    }

    function test_Cancel_LastSecondBeforeDeadlineStillRefunds() public {
        _reg(0);
        vm.warp(CANCEL_AT - 1);
        _cancel(0);
        assertEq(usdc.balanceOf(users[0]), MINT);
    }

    function test_Cancel_RevertsAtOrAfterDeadline() public {
        _reg(0);
        vm.warp(CANCEL_AT);
        vm.prank(users[0]);
        vm.expectRevert(SeatVault.CancellationClosed.selector);
        vault.cancel();
        vm.warp(START_AT + 1 days);
        vm.prank(users[0]);
        vm.expectRevert(SeatVault.CancellationClosed.selector);
        vault.cancel();
        assertEq(usdc.balanceOf(address(vault)), DEP);
    }

    function test_Cancel_RevertsIfNotRegistered() public {
        vm.prank(users[0]);
        vm.expectRevert(SeatVault.InvalidSeatStatus.selector);
        vault.cancel();
    }

    function test_Cancel_CanReRegisterAfterwards() public {
        _reg(0);
        _cancel(0);
        _reg(0);
        assertEq(uint8(_status(users[0])), uint8(SeatVault.Status.Registered));
    }

    function test_Cancel_PromotesWaitlistInFifoOrder() public {
        _regN(3);
        _join(3);
        _join(4);
        _join(5);

        vm.expectEmit(true, false, false, false, address(vault));
        emit SeatVault.SeatPromoted(users[3]);
        _cancel(0);
        assertEq(uint8(_status(users[3])), uint8(SeatVault.Status.Registered));
        assertEq(uint8(_status(users[4])), uint8(SeatVault.Status.Waitlisted));
        assertEq(vault.waitlistHead(), users[4]);
        assertEq(vault.seatOf(users[4]).prev, address(0));
        assertEq(vault.registeredCount(), 3);
        assertEq(vault.waitlistLength(), 2);
        assertEq(usdc.balanceOf(users[0]), MINT);
        // promotion moves no funds: 3 registered + 2 waitlisted deposits remain
        assertEq(usdc.balanceOf(address(vault)), 5 * uint256(DEP));

        _cancel(1);
        assertEq(uint8(_status(users[4])), uint8(SeatVault.Status.Registered));
        assertEq(vault.waitlistHead(), users[5]);
        _cancel(2);
        assertEq(uint8(_status(users[5])), uint8(SeatVault.Status.Registered));
        assertEq(vault.waitlistHead(), address(0));
        assertEq(vault.waitlistTail(), address(0));
        assertEq(vault.waitlistLength(), 0);
        assertEq(vault.registeredCount(), 3);
        assertEq(usdc.balanceOf(address(vault)), 3 * uint256(DEP));
    }

    function test_Cancel_PromotedAttendeeCanCancelWithFullRefund() public {
        _regN(3);
        _join(3);
        _cancel(0);
        _cancel(3);
        assertEq(usdc.balanceOf(users[3]), MINT);
        assertEq(vault.registeredCount(), 2);
    }

    // ---- organizer cancelEvent + emergencyWithdraw ----

    function test_CancelEvent_OnlyOrganizer() public {
        vm.prank(stranger);
        vm.expectRevert(SeatVault.Unauthorized.selector);
        vault.cancelEvent();
    }

    function test_CancelEvent_EmitsAndBlocksNewActivity() public {
        _regN(3);
        vm.expectEmit(false, false, false, false, address(vault));
        emit SeatVault.EventCancelled();
        vm.prank(organizer);
        vault.cancelEvent();
        assertTrue(vault.cancelledByOrganizer());
        assertEq(uint8(vault.phase()), uint8(SeatVault.Phase.Cancelled));

        vm.prank(users[5]);
        vm.expectRevert(SeatVault.EventUnavailable.selector);
        vault.register();
        vm.prank(users[5]);
        vm.expectRevert(SeatVault.EventUnavailable.selector);
        vault.joinWaitlist();
        vm.prank(users[0]);
        vm.expectRevert(SeatVault.EventUnavailable.selector);
        vault.cancel();
        vm.prank(organizer);
        vm.expectRevert(SeatVault.EventUnavailable.selector);
        vault.cancelEvent();
        vm.warp(END_AT + 1);
        vm.prank(organizer);
        vm.expectRevert(SeatVault.FinalizationUnavailable.selector);
        vault.finalize(bytes32(uint256(1)), 1);
    }

    function test_CancelEvent_RevertsAtStartTime() public {
        vm.warp(START_AT);
        vm.prank(organizer);
        vm.expectRevert(SeatVault.EventUnavailable.selector);
        vault.cancelEvent();
    }

    function test_CancelEvent_RevertsOnceFinalized() public {
        _reg(0);
        _finalizeListed(1, 1);
        vm.prank(organizer);
        vm.expectRevert(SeatVault.EventUnavailable.selector);
        vault.cancelEvent();
    }

    function test_EmergencyWithdraw_AfterCancelEventRefundsRegisteredAndWaitlisted() public {
        _regN(3);
        _join(3);
        vm.prank(organizer);
        vault.cancelEvent();

        vm.expectEmit(true, false, false, false, address(vault));
        emit SeatVault.EmergencyRefund(users[0]);
        vm.prank(users[0]);
        vault.emergencyWithdraw();
        vm.prank(users[3]);
        vault.emergencyWithdraw();
        vm.prank(users[1]);
        vault.emergencyWithdraw();
        vm.prank(users[2]);
        vault.emergencyWithdraw();

        for (uint256 i; i < 4; ++i) assertEq(usdc.balanceOf(users[i]), MINT);
        assertEq(usdc.balanceOf(address(vault)), 0);
        assertEq(vault.registeredCount(), 0);
        assertEq(vault.waitlistLength(), 0);

        vm.prank(users[0]);
        vm.expectRevert(SeatVault.InvalidSeatStatus.selector);
        vault.emergencyWithdraw();
        vm.prank(stranger);
        vm.expectRevert(SeatVault.InvalidSeatStatus.selector);
        vault.emergencyWithdraw();
    }

    function test_EmergencyWithdraw_RevertsBeforeEndPlus48hIfNotCancelled() public {
        _regN(2);
        vm.warp(END_AT + 48 hours); // boundary is exclusive
        vm.prank(users[0]);
        vm.expectRevert(SeatVault.EmergencyNotOpen.selector);
        vault.emergencyWithdraw();
        vm.warp(START_AT - 1);
        vm.prank(users[0]);
        vm.expectRevert(SeatVault.EmergencyNotOpen.selector);
        vault.emergencyWithdraw();
    }

    function test_EmergencyWithdraw_AfterEndPlus48hWhenNeverFinalized() public {
        _regN(2);
        vm.warp(END_AT + 48 hours + 1);
        assertEq(uint8(vault.phase()), uint8(SeatVault.Phase.EmergencyOpen));
        vm.prank(users[0]);
        vault.emergencyWithdraw();
        vm.prank(users[1]);
        vault.emergencyWithdraw();
        assertEq(usdc.balanceOf(users[0]), MINT);
        assertEq(usdc.balanceOf(users[1]), MINT);
        assertEq(usdc.balanceOf(address(vault)), 0);
        // finalization is no longer possible after the grace
        vm.prank(organizer);
        vm.expectRevert(SeatVault.FinalizationUnavailable.selector);
        vault.finalize(bytes32(uint256(1)), 1);
    }

    function test_EmergencyWithdraw_WaitlistedWhenNeverFinalized() public {
        _regN(3);
        _join(3);
        vm.warp(END_AT + 48 hours + 1);
        vm.prank(users[3]);
        vault.emergencyWithdraw();
        assertEq(usdc.balanceOf(users[3]), MINT);
        assertEq(vault.waitlistLength(), 0);
    }

    function test_EmergencyWithdraw_RevertsOnceFinalized() public {
        _regN(2);
        _finalizeListed(1, 1);
        vm.warp(END_AT + 48 hours + 1 days);
        vm.prank(users[1]);
        vm.expectRevert(SeatVault.EmergencyNotOpen.selector);
        vault.emergencyWithdraw();
    }

    // ---- setCheckinSigner ----

    function test_SetCheckinSigner_OrganizerOnlyUntilFreeze() public {
        address ns = makeAddr("newSigner");
        vm.prank(stranger);
        vm.expectRevert(SeatVault.Unauthorized.selector);
        vault.setCheckinSigner(ns);

        vm.expectEmit(true, true, false, false, address(vault));
        emit SeatVault.CheckinSignerChanged(signer, ns);
        vm.prank(organizer);
        vault.setCheckinSigner(ns);
        assertEq(vault.checkinSigner(), ns);
    }

    function test_SetCheckinSigner_FrozenAtStartMinus30Minutes() public {
        address ns = makeAddr("newSigner");
        vm.warp(START_AT - 30 minutes - 1);
        vm.prank(organizer);
        vault.setCheckinSigner(ns); // last allowed second
        assertEq(vault.checkinSigner(), ns);

        vm.warp(START_AT - 30 minutes);
        vm.prank(organizer);
        vm.expectRevert(SeatVault.EventUnavailable.selector);
        vault.setCheckinSigner(makeAddr("another"));
        assertEq(vault.checkinSigner(), ns);
    }

    function test_SetCheckinSigner_RevertsZeroAddress() public {
        vm.prank(organizer);
        vm.expectRevert(SeatVault.InvalidSigner.selector);
        vault.setCheckinSigner(address(0));
    }

    // ---- phase ----

    function test_Phase_ProgressesThroughLifecycle() public {
        assertEq(uint8(vault.phase()), uint8(SeatVault.Phase.Open));
        vm.warp(CANCEL_AT);
        assertEq(uint8(vault.phase()), uint8(SeatVault.Phase.CancelClosed));
        vm.warp(START_AT);
        assertEq(uint8(vault.phase()), uint8(SeatVault.Phase.Live));
        vm.warp(END_AT + 1);
        assertEq(uint8(vault.phase()), uint8(SeatVault.Phase.Ended));
        vm.warp(END_AT + 48 hours + 1);
        assertEq(uint8(vault.phase()), uint8(SeatVault.Phase.EmergencyOpen));
    }
}
