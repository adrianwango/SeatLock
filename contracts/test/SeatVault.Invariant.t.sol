// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test, console2} from "forge-std/Test.sol";
import {SeatLockBase, MockUSDC, MerkleHelper} from "./SeatLock.Base.t.sol";
import {SeatVault, PayoutMode} from "../SeatVault.sol";

/// @dev Drives random, time-aware sequences of every vault action. Reverting calls are swallowed.
contract SeatHandler is Test, MerkleHelper {
    SeatVault public vault;
    MockUSDC public usdc;
    uint256 public signerPk;
    address[] public actors;
    address[3] public payees;
    uint256 public dep;

    uint256 public ghostDeposited; // deposits successfully escrowed (booked seats)
    uint256 public ghostPaidOut; // measured outflow from the vault
    uint256 public claimedDeposits; // successful claim() + claimWithReceipt()
    uint256 public bonusClaims;
    mapping(address => bytes32[]) internal _proofs;
    mapping(string => uint256) public hits;

    constructor(SeatVault v, MockUSDC u, uint256 pk, address[] memory a, address[3] memory p) {
        vault = v;
        usdc = u;
        signerPk = pk;
        actors = a;
        payees = p;
        dep = v.deposit();
    }

    function _a(uint256 i) internal view returns (address) {
        return actors[i % actors.length];
    }

    function _bal() internal view returns (uint256) {
        return usdc.balanceOf(address(vault));
    }

    function _out(uint256 before) internal {
        uint256 b = _bal();
        if (b < before) ghostPaidOut += before - b;
    }

    function register(uint256 i) external {
        address a = _a(i);
        uint256 b = _bal();
        vm.prank(a);
        try vault.register() { ghostDeposited += dep; ++hits["register"]; } catch {}
        _out(b);
    }

    function join(uint256 i) external {
        address a = _a(i);
        uint256 b = _bal();
        vm.prank(a);
        try vault.joinWaitlist() { ghostDeposited += dep; ++hits["join"]; } catch {}
        _out(b);
    }

    function cancel(uint256 i) external {
        uint256 b = _bal();
        vm.prank(_a(i));
        try vault.cancel() { ++hits["cancel"]; } catch {}
        _out(b);
    }

    function leave(uint256 i) external {
        uint256 b = _bal();
        vm.prank(_a(i));
        try vault.leaveWaitlist() {} catch {}
        _out(b);
    }

    function emergency(uint256 i) external {
        uint256 b = _bal();
        vm.prank(_a(i));
        try vault.emergencyWithdraw() { ++hits["emergency"]; } catch {}
        _out(b);
    }

    function cancelEvent(uint256 seed) external {
        if (seed % 200 != 0) return; // rare
        vm.prank(vault.organizer());
        try vault.cancelEvent() { ++hits["cancelEvent"]; } catch {}
    }

    uint256 public stage;

    /// @dev Sequentially moves time through the lifecycle milestones; gated so each stage lasts many calls.
    function advance(uint256 k) external {
        if (k % 8 != 0) return;
        uint256 t;
        if (stage == 0) t = vault.cancelDeadline();
        else if (stage == 1) t = vault.startTime();
        else if (stage == 2) t = uint256(vault.endTime()) + 1;
        else if (stage == 3) t = uint256(vault.endTime()) + vault.FINALIZE_GRACE() + 1;
        else if (vault.finalized()) t = uint256(vault.finalizedAt()) + vault.DISPUTE_WINDOW() + vault.RECONCILE_GRACE() + 1;
        else return;
        if (t > block.timestamp) vm.warp(t);
        if (stage < 5) ++stage;
    }

    function warpSmall(uint256 s) external {
        vm.warp(block.timestamp + (s % 1 hours));
    }

    function finalize(uint256 seed) external {
        if (vault.finalized() || vault.cancelledByOrganizer()) return;
        address[] memory sel = new address[](actors.length);
        uint256 cnt;
        for (uint256 i; i < actors.length; ++i) {
            if ((seed >> i) & 1 == 1 && vault.seatOf(actors[i]).status == SeatVault.Status.Registered) {
                sel[cnt++] = actors[i];
            }
        }
        if (cnt == 0) return;
        bytes32[] memory leaves = new bytes32[](cnt);
        for (uint256 i; i < cnt; ++i) leaves[i] = _leafOf(sel[i]);
        (bytes32 root,) = _merkle(leaves, 0);
        vm.prank(vault.organizer());
        try vault.finalize(root, uint32(cnt)) {
            ++hits["finalize"];
            for (uint256 i; i < cnt; ++i) {
                (, bytes32[] memory p) = _merkle(leaves, i);
                _proofs[sel[i]] = p;
            }
        } catch {}
    }

    function claim(uint256 i) external {
        address a = _a(i);
        uint256 b = _bal();
        vm.prank(a);
        try vault.claim(_proofs[a]) { ++claimedDeposits; ++hits["claim"]; } catch {}
        _out(b);
    }

    function receipt(uint256 i) external {
        address a = _a(i);
        uint64 ts = vault.startTime();
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(signerPk, vault.checkInDigest(a, ts));
        uint256 b = _bal();
        vm.prank(a);
        try vault.claimWithReceipt(ts, abi.encodePacked(r, s, v)) { ++claimedDeposits; ++hits["receipt"]; } catch {}
        _out(b);
    }

    function reconcile(uint256 i) external {
        address a = _a(i);
        try vault.reconcileOverlap(a, _proofs[a]) { ++hits["reconcile"]; } catch {}
    }

    function settle() external {
        try vault.settle() { ++hits["settle"]; } catch {}
    }

    function bonus(uint256 i) external {
        uint256 b = _bal();
        vm.prank(_a(i));
        try vault.claimBonus() { ++bonusClaims; ++hits["bonus"]; } catch {}
        _out(b);
    }

    function withdraw(uint256 i) external {
        uint256 b = _bal();
        vm.prank(payees[i % 3]);
        try vault.withdrawPayout() { ++hits["withdraw"]; } catch {}
        _out(b);
    }
}

abstract contract SeatInvariantBase is SeatLockBase {
    SeatHandler internal handler;

    function _mode() internal pure virtual returns (PayoutMode);

    function setUp() public virtual override {
        super.setUp();
        _newVault(_mode(), 4);
        address[] memory a = new address[](10);
        for (uint256 i; i < 10; ++i) a[i] = users[i];
        handler = new SeatHandler(vault, usdc, signerPk, a, [treasury, organizer, charity]);
        targetContract(address(handler));
        bytes4[] memory sels = new bytes4[](15);
        sels[0] = SeatHandler.register.selector;
        sels[1] = SeatHandler.join.selector;
        sels[2] = SeatHandler.cancel.selector;
        sels[3] = SeatHandler.leave.selector;
        sels[4] = SeatHandler.emergency.selector;
        sels[5] = SeatHandler.cancelEvent.selector;
        sels[6] = SeatHandler.advance.selector;
        sels[7] = SeatHandler.finalize.selector;
        sels[8] = SeatHandler.claim.selector;
        sels[9] = SeatHandler.receipt.selector;
        sels[10] = SeatHandler.reconcile.selector;
        sels[11] = SeatHandler.settle.selector;
        sels[12] = SeatHandler.bonus.selector;
        sels[13] = SeatHandler.withdraw.selector;
        sels[14] = SeatHandler.warpSmall.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: sels}));
    }

    function afterInvariant() public view {
        string[11] memory names = ["register", "join", "cancel", "emergency", "cancelEvent", "finalize", "claim", "receipt", "reconcile", "settle", "bonus"];
        for (uint256 i; i < names.length; ++i) console2.log(names[i], handler.hits(names[i]));
        console2.log("withdraw", handler.hits("withdraw"));
    }

    /// @dev Money out never exceeds money in.
    /// forge-config: default.invariant.runs = 128
    /// forge-config: default.invariant.depth = 1000
    function invariant_PaidOutNeverExceedsDeposited() public view {
        assertLe(handler.ghostPaidOut(), handler.ghostDeposited());
    }

    /// @dev The vault always holds enough USDC to honour every claim that can still be made.
    /// forge-config: default.invariant.runs = 128
    /// forge-config: default.invariant.depth = 1000
    function invariant_VaultCoversAllEntitlements() public view {
        uint256 dep = handler.dep();
        uint256 bal = usdc.balanceOf(address(vault));
        uint256 wl = vault.waitlistLength() * dep;
        if (!vault.finalized()) {
            // pre-finalization: balance is exactly the escrowed seat + waitlist deposits
            assertEq(bal, (uint256(vault.registeredCount()) + vault.waitlistLength()) * dep);
            return;
        }
        uint256 reg = vault.registeredAtFinalize();
        uint256 claimed = handler.claimedDeposits();
        if (!vault.settled()) {
            assertEq(bal, (reg - claimed) * dep + wl);
            return;
        }
        uint256 attended = uint256(vault.declaredAttended()) + vault.receiptClaims();
        if (attended > reg) attended = reg;
        uint256 outstanding = (attended - claimed) * dep + wl;
        if (vault.mode() == PayoutMode.SplitAttendees) {
            outstanding += (attended - handler.bonusClaims()) * vault.bonusPerAttendee();
        }
        outstanding += vault.pendingPayout(treasury) + vault.pendingPayout(organizer) + vault.pendingPayout(charity);
        assertGe(bal, outstanding);
    }

    /// @dev Claimed deposits can never exceed the attendance slots settlement paid for.
    /// forge-config: default.invariant.runs = 128
    /// forge-config: default.invariant.depth = 1000
    function invariant_ClaimsBoundedByRegisteredAtFinalize() public view {
        if (vault.finalized()) assertLe(handler.claimedDeposits(), vault.registeredAtFinalize());
    }

    /// @dev Waitlist bookkeeping: length matches walking the linked list head -> tail.
    /// forge-config: default.invariant.runs = 128
    /// forge-config: default.invariant.depth = 1000
    function invariant_WaitlistLinkedListConsistent() public view {
        uint256 len;
        address cur = vault.waitlistHead();
        address prev = address(0);
        while (cur != address(0)) {
            SeatVault.Seat memory s = vault.seatOf(cur);
            assertEq(uint8(s.status), uint8(SeatVault.Status.Waitlisted));
            assertEq(s.prev, prev);
            prev = cur;
            cur = s.next;
            ++len;
            assertLe(len, 10);
        }
        assertEq(len, vault.waitlistLength());
        assertEq(prev, vault.waitlistTail());
        assertLe(vault.registeredCount(), vault.capacity());
    }
}

contract SeatInvariantSplitTest is SeatInvariantBase {
    function _mode() internal pure override returns (PayoutMode) {
        return PayoutMode.SplitAttendees;
    }
}

contract SeatInvariantCoverTest is SeatInvariantBase {
    function _mode() internal pure override returns (PayoutMode) {
        return PayoutMode.OrganizerCover;
    }
}

contract SeatInvariantCharityTest is SeatInvariantBase {
    function _mode() internal pure override returns (PayoutMode) {
        return PayoutMode.Charity;
    }
}
