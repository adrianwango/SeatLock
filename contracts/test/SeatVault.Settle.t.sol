// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {SeatLockBase} from "./SeatLock.Base.t.sol";
import {SeatVault, PayoutMode} from "../SeatVault.sol";

/// @dev Scenario: 10 registered x 100 USDC = 1000. 6 attend and claim => 400 slashed.
/// 5% protocol fee => fee 20, distributable 380 (when a treasury is set).
contract SeatVaultSettleTest is SeatLockBase {
    uint256 internal constant SLASHED = 400e6;
    uint256 internal constant FEE = 20e6;
    uint256 internal constant DISTRIBUTABLE = 380e6;

    function _scenario(PayoutMode mode) internal {
        _newVault(mode, 10);
        _regN(10);
        _finalizeListed(6, 6);
        for (uint256 i; i < 6; ++i) _claim(6, i);
        _toSettle();
    }

    function _withdraw(address who) internal returns (uint256 got) {
        uint256 before = usdc.balanceOf(who);
        vm.prank(who);
        vault.withdrawPayout();
        got = usdc.balanceOf(who) - before;
    }

    // ---- OrganizerCover ----

    function test_Settle_OrganizerCoverWithTreasury() public {
        _scenario(PayoutMode.OrganizerCover);
        assertEq(usdc.balanceOf(address(vault)), SLASHED);
        vm.expectEmit(false, false, false, true, address(vault));
        emit SeatVault.Settled(SLASHED, FEE, DISTRIBUTABLE, 0);
        vm.prank(stranger);
        vault.settle();
        assertTrue(vault.settled());
        assertEq(vault.pendingPayout(treasury), FEE);
        assertEq(vault.pendingPayout(organizer), DISTRIBUTABLE);
        assertEq(vault.bonusPerAttendee(), 0);

        vm.expectEmit(true, false, false, true, address(vault));
        emit SeatVault.PayoutWithdrawn(treasury, FEE);
        vm.prank(treasury);
        vault.withdrawPayout();
        assertEq(usdc.balanceOf(treasury), FEE);
        assertEq(vault.pendingPayout(treasury), 0);
        assertEq(_withdraw(organizer), DISTRIBUTABLE);
        assertEq(usdc.balanceOf(address(vault)), 0);
    }

    function test_Settle_OrganizerCoverNoTreasury() public {
        vm.prank(admin);
        factory.setTreasury(address(0));
        _scenario(PayoutMode.OrganizerCover);
        assertEq(vault.treasury(), address(0));
        assertEq(vault.feeBps(), 500);
        vm.expectEmit(false, false, false, true, address(vault));
        emit SeatVault.Settled(SLASHED, 0, SLASHED, 0);
        vault.settle();
        assertEq(vault.pendingPayout(address(0)), 0);
        assertEq(vault.pendingPayout(organizer), SLASHED);
        assertEq(_withdraw(organizer), SLASHED);
        assertEq(usdc.balanceOf(address(vault)), 0);
    }

    // ---- Charity ----

    function test_Settle_CharityWithTreasury() public {
        _scenario(PayoutMode.Charity);
        vault.settle();
        assertEq(vault.pendingPayout(treasury), FEE);
        assertEq(vault.pendingPayout(charity), DISTRIBUTABLE);
        assertEq(vault.pendingPayout(organizer), 0);
        assertEq(_withdraw(charity), DISTRIBUTABLE);
        assertEq(_withdraw(treasury), FEE);
        assertEq(usdc.balanceOf(address(vault)), 0);
    }

    function test_Settle_CharityNoTreasury() public {
        vm.prank(admin);
        factory.setTreasury(address(0));
        _scenario(PayoutMode.Charity);
        vault.settle();
        assertEq(vault.pendingPayout(charity), SLASHED);
        assertEq(_withdraw(charity), SLASHED);
        assertEq(usdc.balanceOf(address(vault)), 0);
    }

    function test_Settle_ZeroFeeBpsWithTreasury() public {
        vm.prank(admin);
        factory.setProtocolFeeBps(0);
        _scenario(PayoutMode.Charity);
        vault.settle();
        assertEq(vault.pendingPayout(treasury), 0);
        assertEq(vault.pendingPayout(charity), SLASHED);
    }

    // ---- SplitAttendees ----

    function test_Settle_SplitAttendeesWithTreasuryAndBonuses() public {
        _scenario(PayoutMode.SplitAttendees);
        uint256 bonus = DISTRIBUTABLE / 6; // 63_333_333
        uint256 dust = DISTRIBUTABLE - bonus * 6; // 2
        assertEq(dust, 2);

        vm.expectEmit(false, false, false, true, address(vault));
        emit SeatVault.Settled(SLASHED, FEE, DISTRIBUTABLE, bonus);
        vault.settle();
        assertEq(vault.bonusPerAttendee(), bonus);
        assertEq(vault.pendingPayout(treasury), FEE);
        assertEq(vault.pendingPayout(organizer), dust);

        vm.expectEmit(true, false, false, true, address(vault));
        emit SeatVault.BonusClaimed(users[0], bonus);
        vm.prank(users[0]);
        vault.claimBonus();
        assertEq(usdc.balanceOf(users[0]), MINT + bonus);
        for (uint256 i = 1; i < 6; ++i) {
            uint256 before = usdc.balanceOf(users[i]);
            vm.prank(users[i]);
            vault.claimBonus();
            assertEq(usdc.balanceOf(users[i]) - before, bonus);
        }
        assertEq(_withdraw(treasury), FEE);
        assertEq(_withdraw(organizer), dust);
        // exact accounting: everything distributed, nothing stranded
        assertEq(usdc.balanceOf(address(vault)), 0);
        // each attendee ends with deposit back + bonus
        assertEq(usdc.balanceOf(users[0]), MINT + bonus);
        // non-attendee lost their stake
        assertEq(usdc.balanceOf(users[9]), MINT - DEP);
    }

    function test_Settle_SplitAttendeesNoTreasury() public {
        vm.prank(admin);
        factory.setTreasury(address(0));
        _scenario(PayoutMode.SplitAttendees);
        vault.settle();
        uint256 bonus = SLASHED / 6; // 66_666_666
        assertEq(vault.bonusPerAttendee(), bonus);
        assertEq(vault.pendingPayout(organizer), SLASHED - bonus * 6);
        for (uint256 i; i < 6; ++i) {
            vm.prank(users[i]);
            vault.claimBonus();
        }
        _withdraw(organizer);
        assertEq(usdc.balanceOf(address(vault)), 0);
    }

    function test_ClaimBonus_FirstCallTriggersSettlement() public {
        _scenario(PayoutMode.SplitAttendees);
        assertFalse(vault.settled());
        vm.prank(users[0]);
        vault.claimBonus();
        assertTrue(vault.settled());
        assertEq(usdc.balanceOf(users[0]), MINT + DISTRIBUTABLE / 6);
    }

    function test_ClaimBonus_RevertsBeforeSettleWindow() public {
        _newVault(PayoutMode.SplitAttendees, 10);
        _regN(4);
        _finalizeListed(2, 2);
        _claim(2, 0);
        vm.prank(users[0]);
        vm.expectRevert(SeatVault.DisputeWindowOpen.selector);
        vault.claimBonus();
    }

    function test_ClaimBonus_RevertsTwiceOrWithoutClaimedDeposit() public {
        _scenario(PayoutMode.SplitAttendees);
        vm.prank(users[0]);
        vault.claimBonus();
        vm.prank(users[0]);
        vm.expectRevert(SeatVault.BonusUnavailable.selector);
        vault.claimBonus();
        // registered non-attendee / never-registered caller
        vm.prank(users[8]);
        vm.expectRevert(SeatVault.BonusUnavailable.selector);
        vault.claimBonus();
        vm.prank(stranger);
        vm.expectRevert(SeatVault.BonusUnavailable.selector);
        vault.claimBonus();
    }

    function test_ClaimBonus_RevertsInNonSplitModes() public {
        _scenario(PayoutMode.OrganizerCover);
        vm.prank(users[0]);
        vm.expectRevert(SeatVault.BonusUnavailable.selector);
        vault.claimBonus();
    }

    function test_ClaimBonus_ReceiptClaimantsGetBonusToo() public {
        _newVault(PayoutMode.SplitAttendees, 10);
        _regN(10);
        _finalizeListed(4, 4);
        for (uint256 i; i < 4; ++i) _claim(4, i);
        _receipt(4);
        _receipt(5);
        _toSettle();
        vault.settle();
        // attended = 4 + 2 = 6 -> identical numbers as the scenario
        assertEq(vault.bonusPerAttendee(), DISTRIBUTABLE / 6);
        vm.prank(users[5]);
        vault.claimBonus();
        assertEq(usdc.balanceOf(users[5]), MINT + DISTRIBUTABLE / 6);
    }

    // ---- attendance cap ----

    function test_Settle_AttendanceCappedAtRegisteredWhenOverlapUnreconciled() public {
        _newVault(PayoutMode.SplitAttendees, 3);
        _regN(3);
        _finalizeListed(3, 3);
        _receipt(2); // also in tree: double-counted (3 + 1 > 3)
        _claim(3, 0);
        _claim(3, 1);
        _toSettle();
        vm.expectEmit(false, false, false, true, address(vault));
        emit SeatVault.Settled(0, 0, 0, 0);
        vault.settle();
        for (uint256 i; i < 3; ++i) {
            vm.prank(users[i]);
            vault.claimBonus(); // zero bonus, no transfer, must not revert
        }
        assertEq(usdc.balanceOf(address(vault)), 0);
        vm.prank(stranger);
        vm.expectRevert(SeatVault.NoPayout.selector);
        vault.withdrawPayout();
    }

    // ---- withdrawPayout ----

    function test_WithdrawPayout_RevertsWhenNothingOrTwice() public {
        _scenario(PayoutMode.OrganizerCover);
        vault.settle();
        vm.prank(stranger);
        vm.expectRevert(SeatVault.NoPayout.selector);
        vault.withdrawPayout();
        vm.prank(users[0]); // attendees have no payout in this mode
        vm.expectRevert(SeatVault.NoPayout.selector);
        vault.withdrawPayout();
        _withdraw(organizer);
        vm.prank(organizer);
        vm.expectRevert(SeatVault.NoPayout.selector);
        vault.withdrawPayout();
    }

    function test_WithdrawPayout_BeforeSettleHasNothing() public {
        _scenario(PayoutMode.OrganizerCover);
        vm.prank(organizer);
        vm.expectRevert(SeatVault.NoPayout.selector);
        vault.withdrawPayout();
    }

    function test_Settle_WithNoClaimsLeavesUnclaimedEntitlementsInVault() public {
        _newVault(PayoutMode.OrganizerCover, 10);
        _regN(10);
        _finalizeListed(6, 6);
        _toSettle();
        vault.settle();
        // nobody claimed yet: vault must still hold all deposits
        assertEq(usdc.balanceOf(address(vault)), 10 * uint256(DEP));
        _withdraw(organizer);
        _withdraw(treasury);
        assertEq(usdc.balanceOf(address(vault)), 6 * uint256(DEP));
        for (uint256 i; i < 6; ++i) _claim(6, i);
        assertEq(usdc.balanceOf(address(vault)), 0);
    }
}
