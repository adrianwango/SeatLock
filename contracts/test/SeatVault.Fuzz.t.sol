// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {SeatLockBase} from "./SeatLock.Base.t.sol";
import {EventFactory} from "../EventFactory.sol";
import {SeatVault, PayoutMode} from "../SeatVault.sol";

contract SeatVaultFuzzTest is SeatLockBase {
    uint256 internal constant FUND = 1e18;

    function _newVaultDep(PayoutMode mode, uint32 cap, uint96 dep) internal {
        EventFactory.CreateParams memory p = _params(mode, cap);
        p.deposit = dep;
        vm.prank(organizer);
        (, address v) = factory.createEvent(p);
        vault = SeatVault(v);
        for (uint256 i; i < NUSERS; ++i) {
            usdc.mint(users[i], FUND);
            vm.prank(users[i]);
            usdc.approve(v, type(uint256).max);
        }
    }

    function _payoutIfAny(address who) internal {
        if (who != address(0) && vault.pendingPayout(who) != 0) {
            vm.prank(who);
            vault.withdrawPayout();
        }
    }

    struct Case {
        uint256 n;
        uint256 d;
        uint256 c;
        uint256 r;
        uint256 feeBps;
        uint96 dep;
        PayoutMode mode;
        bool hasTreasury;
    }

    function _runCase(Case memory k) internal {
        vm.startPrank(admin);
        factory.setProtocolFeeBps(uint16(k.feeBps));
        factory.setTreasury(k.hasTreasury ? treasury : address(0));
        vm.stopPrank();

        _newVaultDep(k.mode, 40, k.dep);
        _regN(k.n);
        assertEq(usdc.balanceOf(address(vault)), k.n * uint256(k.dep));

        _finalizeListed(k.d, uint32(k.d));
        for (uint256 i; i < k.c; ++i) _claim(k.d, i);
        for (uint256 j; j < k.r; ++j) _receipt(k.d + j);
        _toSettle();
        vault.settle();
    }

    function _bonusFor(Case memory k) internal pure returns (uint256 bonus, uint256 fee) {
        uint256 attended = k.d + k.r;
        uint256 slashed = (k.n - attended) * uint256(k.dep);
        fee = k.hasTreasury ? slashed * k.feeBps / 10_000 : 0;
        bonus = k.mode == PayoutMode.SplitAttendees ? (slashed - fee) / attended : 0;
    }

    function _drain(Case memory k, uint256 bonus) internal {
        if (k.mode == PayoutMode.SplitAttendees) {
            for (uint256 i; i < k.c; ++i) {
                vm.prank(users[i]);
                vault.claimBonus();
            }
            for (uint256 j; j < k.r; ++j) {
                vm.prank(users[k.d + j]);
                vault.claimBonus();
            }
        }
        _payoutIfAny(treasury);
        _payoutIfAny(organizer);
        _payoutIfAny(charity);

        // PROPERTY: never paid more than deposited; remainder is exactly the unclaimed entitlements
        uint256 remaining = usdc.balanceOf(address(vault));
        assertLe(remaining, k.n * uint256(k.dep));
        assertEq(remaining, (k.d - k.c) * (uint256(k.dep) + bonus));

        // late claimants collect and the vault drains to exactly zero
        for (uint256 i = k.c; i < k.d; ++i) {
            _claim(k.d, i);
            if (k.mode == PayoutMode.SplitAttendees) {
                vm.prank(users[i]);
                vault.claimBonus();
            }
        }
        assertEq(usdc.balanceOf(address(vault)), 0);
    }

    /// @dev n registered; d listed+declared (first c claim by Merkle); r unlisted receipt claimants.
    function testFuzz_SettleSolvencyAndExactAccounting(
        uint8 nR, uint8 dR, uint8 cR, uint8 rR, uint8 modeR, uint16 feeR, bool hasTreasury, uint96 depR
    ) public {
        Case memory k;
        k.n = bound(nR, 1, 30);
        k.d = bound(dR, 1, k.n);
        k.c = bound(cR, 0, k.d);
        k.r = bound(rR, 0, k.n - k.d);
        k.dep = uint96(bound(depR, 1, 1e12));
        k.mode = PayoutMode(bound(modeR, 0, 2));
        k.feeBps = bound(feeR, 0, 1000);
        k.hasTreasury = hasTreasury;

        _runCase(k);
        (uint256 bonus, uint256 fee) = _bonusFor(k);
        assertEq(vault.bonusPerAttendee(), bonus);
        assertEq(vault.pendingPayout(treasury), fee);
        _drain(k, bonus);
    }

    /// @dev Unreconciled overlap (listed users that also claim by receipt) must never overdraw the vault.
    function testFuzz_OverlapNeverOverdraws(uint8 nR, uint8 dR, uint8 oR, uint8 modeR) public {
        uint256 n = bound(nR, 1, 20);
        uint256 d = bound(dR, 1, n);
        uint256 o = bound(oR, 0, d); // first `o` listed users use receipts instead of Merkle
        PayoutMode mode = PayoutMode(bound(modeR, 0, 2));
        _newVault(mode, 40);
        _regN(n);
        _finalizeListed(d, uint32(d));
        for (uint256 i; i < o; ++i) _receipt(i);
        for (uint256 i = o; i < d; ++i) _claim(d, i);
        _toSettle();
        vault.settle();
        if (mode == PayoutMode.SplitAttendees) {
            for (uint256 i; i < d; ++i) {
                vm.prank(users[i]);
                vault.claimBonus();
            }
        }
        address[3] memory payees = [treasury, organizer, charity];
        for (uint256 k; k < 3; ++k) {
            if (vault.pendingPayout(payees[k]) != 0) {
                vm.prank(payees[k]);
                vault.withdrawPayout();
            }
        }
        // every real claimant was paid with no revert; what stays behind is exactly the
        // over-counted (never payable) attendance slots, i.e. dust-like conservative leftover.
        uint256 attended = d + o > n ? n : d + o;
        assertEq(
            usdc.balanceOf(address(vault)), (attended - d) * (uint256(DEP) + vault.bonusPerAttendee())
        );
    }

    /// @dev Reconciling every overlap makes accounting exact again.
    function testFuzz_ReconcileMakesAccountingExact(uint8 nR, uint8 dR, uint8 oR) public {
        uint256 n = bound(nR, 2, 20);
        uint256 d = bound(dR, 1, n);
        uint256 o = bound(oR, 0, d);
        _newVault(PayoutMode.OrganizerCover, 40);
        _regN(n);
        _finalizeListed(d, uint32(d));
        for (uint256 i; i < o; ++i) _receipt(i);
        for (uint256 i; i < o; ++i) vault.reconcileOverlap(users[i], _proof(d, i));
        for (uint256 i = o; i < d; ++i) _claim(d, i);
        assertEq(vault.receiptClaims(), 0);
        assertEq(vault.merkleClaims(), d);
        _toSettle();
        vault.settle();
        uint256 slashed = (n - d) * uint256(DEP);
        assertEq(usdc.balanceOf(address(vault)), slashed);
        assertEq(vault.pendingPayout(treasury) + vault.pendingPayout(organizer), slashed);
    }

    /// @dev Cancel always refunds exactly the deposit, whatever its size.
    function testFuzz_CancelRefundsExactDeposit(uint96 depR) public {
        uint96 dep = uint96(bound(depR, 1, 1e15));
        _newVaultDep(PayoutMode.SplitAttendees, 5, dep);
        _reg(0);
        assertEq(usdc.balanceOf(users[0]), FUND - dep);
        vm.prank(users[0]);
        vault.cancel();
        assertEq(usdc.balanceOf(users[0]), FUND);
        assertEq(usdc.balanceOf(address(vault)), 0);
    }

    /// @dev Any subset of waitlisters leaving keeps FIFO promotion order of the remainder.
    function testFuzz_WaitlistFifoSurvivesArbitraryLeaves(uint8 mask) public {
        _newVault(PayoutMode.SplitAttendees, 2);
        _regN(2);
        for (uint256 i; i < 8; ++i) _join(2 + i);
        uint256[] memory remaining = new uint256[](8);
        uint256 len;
        for (uint256 i; i < 8; ++i) {
            if (mask & (1 << i) != 0) {
                vm.prank(users[2 + i]);
                vault.leaveWaitlist();
            } else {
                remaining[len++] = 2 + i;
            }
        }
        assertEq(vault.waitlistLength(), len);
        if (len > 0) assertEq(vault.waitlistHead(), users[remaining[0]]);
        if (len > 0) assertEq(vault.waitlistTail(), users[remaining[len - 1]]);

        // each cancel promotes exactly the next waitlister in join order
        for (uint256 k; k < 2; ++k) {
            vm.prank(users[k]);
            vault.cancel();
            if (k < len) {
                assertEq(uint8(_status(users[remaining[k]])), uint8(SeatVault.Status.Registered));
            }
            if (k + 1 < len) {
                assertEq(uint8(_status(users[remaining[k + 1]])), uint8(SeatVault.Status.Waitlisted));
            }
        }
        uint256 promoted = len < 2 ? len : 2;
        assertEq(vault.waitlistLength(), len - promoted);
        assertEq(vault.registeredCount(), promoted);
        assertEq(usdc.balanceOf(address(vault)), (promoted + len - promoted) * uint256(DEP));
    }
}
