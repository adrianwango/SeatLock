// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {SeatLockBase} from "./SeatLock.Base.t.sol";
import {EventFactory} from "../EventFactory.sol";
import {SeatVault, PayoutMode} from "../SeatVault.sol";

contract EventFactoryTest is SeatLockBase {
    function _create(EventFactory.CreateParams memory p) internal returns (uint256 id, address v) {
        vm.prank(organizer);
        (id, v) = factory.createEvent(p);
    }

    function _expectInvalid(EventFactory.CreateParams memory p, bytes4 sel) internal {
        vm.expectRevert(sel);
        vm.prank(organizer);
        factory.createEvent(p);
    }

    // ---- constructor / admin ----

    function test_Constructor_SetsState() public view {
        assertEq(address(factory.usdc()), address(usdc));
        assertEq(factory.owner(), admin);
        assertEq(factory.treasury(), treasury);
        assertEq(factory.protocolFeeBps(), 500);
        assertEq(factory.eventCount(), 0);
        assertEq(factory.MAX_FEE_BPS(), 1000);
    }

    function test_Constructor_EmitsInitialEvents() public {
        vm.expectEmit(true, true, false, false);
        emit EventFactory.TreasuryChanged(address(0), treasury);
        vm.expectEmit(false, false, false, true);
        emit EventFactory.ProtocolFeeBpsChanged(0, 300);
        new EventFactory(IERC20(address(usdc)), admin, treasury, 300);
    }

    function test_Constructor_RevertsZeroToken() public {
        vm.expectRevert(EventFactory.InvalidToken.selector);
        new EventFactory(IERC20(address(0)), admin, treasury, 0);
    }

    function test_Constructor_RevertsFeeTooHigh() public {
        vm.expectRevert(EventFactory.FeeTooHigh.selector);
        new EventFactory(IERC20(address(usdc)), admin, treasury, 1001);
    }

    function test_Constructor_AllowsMaxFeeAndZeroTreasury() public {
        EventFactory f = new EventFactory(IERC20(address(usdc)), admin, address(0), 1000);
        assertEq(f.protocolFeeBps(), 1000);
        assertEq(f.treasury(), address(0));
    }

    function test_SetTreasury_OwnerOnlyAndEmits() public {
        address nt = makeAddr("newTreasury");
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, stranger));
        factory.setTreasury(nt);

        vm.expectEmit(true, true, false, false, address(factory));
        emit EventFactory.TreasuryChanged(treasury, nt);
        vm.prank(admin);
        factory.setTreasury(nt);
        assertEq(factory.treasury(), nt);
    }

    function test_SetProtocolFeeBps_OwnerOnlyCapAndEmits() public {
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, stranger));
        factory.setProtocolFeeBps(100);

        vm.prank(admin);
        vm.expectRevert(EventFactory.FeeTooHigh.selector);
        factory.setProtocolFeeBps(1001);

        vm.expectEmit(false, false, false, true, address(factory));
        emit EventFactory.ProtocolFeeBpsChanged(500, 1000);
        vm.prank(admin);
        factory.setProtocolFeeBps(1000);
        assertEq(factory.protocolFeeBps(), 1000);
    }

    function test_OwnershipTransferIsTwoStep() public {
        vm.prank(admin);
        factory.transferOwnership(stranger);
        assertEq(factory.owner(), admin);
        vm.prank(stranger);
        factory.acceptOwnership();
        assertEq(factory.owner(), stranger);
    }

    function test_FeeChangesOnlyAffectFutureVaults() public {
        _newVault(PayoutMode.OrganizerCover, 5);
        SeatVault first = vault;
        vm.startPrank(admin);
        factory.setProtocolFeeBps(1000);
        factory.setTreasury(address(0));
        vm.stopPrank();
        assertEq(first.feeBps(), 500);
        assertEq(first.treasury(), treasury);
        _newVault(PayoutMode.OrganizerCover, 5);
        assertEq(vault.feeBps(), 1000);
        assertEq(vault.treasury(), address(0));
    }

    // ---- createEvent validation ----

    function test_Create_RevertsZeroDeposit() public {
        EventFactory.CreateParams memory p = _params(PayoutMode.SplitAttendees, 5);
        p.deposit = 0;
        _expectInvalid(p, EventFactory.InvalidDeposit.selector);
    }

    function test_Create_RevertsBadCapacity() public {
        EventFactory.CreateParams memory p = _params(PayoutMode.SplitAttendees, 0);
        _expectInvalid(p, EventFactory.InvalidCapacity.selector);
        p.capacity = 5001;
        _expectInvalid(p, EventFactory.InvalidCapacity.selector);
    }

    function test_Create_AcceptsMaxCapacity() public {
        EventFactory.CreateParams memory p = _params(PayoutMode.SplitAttendees, 5000);
        (uint256 id,) = _create(p);
        assertEq(id, 1);
    }

    function test_Create_RevertsCancelDeadlineNotInFuture() public {
        EventFactory.CreateParams memory p = _params(PayoutMode.SplitAttendees, 5);
        p.cancelDeadline = uint64(block.timestamp); // == now is invalid
        _expectInvalid(p, EventFactory.InvalidSchedule.selector);
        p.cancelDeadline = uint64(block.timestamp - 1);
        _expectInvalid(p, EventFactory.InvalidSchedule.selector);
    }

    function test_Create_RevertsCancelDeadlineAfterStart() public {
        EventFactory.CreateParams memory p = _params(PayoutMode.SplitAttendees, 5);
        p.cancelDeadline = START_AT + 1;
        _expectInvalid(p, EventFactory.InvalidSchedule.selector);
    }

    function test_Create_AllowsCancelDeadlineEqualStart() public {
        EventFactory.CreateParams memory p = _params(PayoutMode.SplitAttendees, 5);
        p.cancelDeadline = START_AT;
        (uint256 id,) = _create(p);
        assertEq(id, 1);
    }

    function test_Create_RevertsStartNotBeforeEnd() public {
        EventFactory.CreateParams memory p = _params(PayoutMode.SplitAttendees, 5);
        p.endTime = START_AT;
        _expectInvalid(p, EventFactory.InvalidSchedule.selector);
    }

    function test_Create_RevertsDurationOverSevenDays() public {
        EventFactory.CreateParams memory p = _params(PayoutMode.SplitAttendees, 5);
        p.endTime = START_AT + 7 days + 1;
        _expectInvalid(p, EventFactory.InvalidSchedule.selector);
        p.endTime = START_AT + 7 days; // exactly 7 days is fine
        (uint256 id,) = _create(p);
        assertEq(id, 1);
    }

    function test_Create_RevertsZeroSigner() public {
        EventFactory.CreateParams memory p = _params(PayoutMode.SplitAttendees, 5);
        p.checkinSigner = address(0);
        _expectInvalid(p, EventFactory.InvalidCheckinSigner.selector);
    }

    function test_Create_RevertsCharityMismatch() public {
        EventFactory.CreateParams memory p = _params(PayoutMode.Charity, 5);
        p.charity = address(0);
        _expectInvalid(p, EventFactory.InvalidCharity.selector);
        p = _params(PayoutMode.SplitAttendees, 5);
        p.charity = charity;
        _expectInvalid(p, EventFactory.InvalidCharity.selector);
        p = _params(PayoutMode.OrganizerCover, 5);
        p.charity = charity;
        _expectInvalid(p, EventFactory.InvalidCharity.selector);
    }

    function test_Create_RevertsMetadataTooLong() public {
        EventFactory.CreateParams memory p = _params(PayoutMode.SplitAttendees, 5);
        p.metadataURI = string(new bytes(2049));
        _expectInvalid(p, EventFactory.MetadataTooLong.selector);
        p.metadataURI = string(new bytes(2048));
        (uint256 id,) = _create(p);
        assertEq(id, 1);
    }

    // ---- registry ----

    function test_Create_RegistersVaultAndEmits() public {
        address predicted = vm.computeCreateAddress(address(factory), vm.getNonce(address(factory)));
        EventFactory.CreateParams memory p = _params(PayoutMode.Charity, 7);

        vm.expectEmit(true, true, true, true, address(factory));
        emit EventFactory.EventCreated(1, predicted, organizer, DEP, 7, CANCEL_AT, START_AT, END_AT, PayoutMode.Charity);
        (uint256 id, address v) = _create(p);

        assertEq(id, 1);
        assertEq(v, predicted);
        assertEq(factory.eventCount(), 1);
        assertEq(factory.vaultOf(1), v);
        assertEq(factory.organizerOf(1), organizer);

        SeatVault.Config memory c = SeatVault(v).getConfig();
        assertEq(address(c.usdc), address(usdc));
        assertEq(c.factory, address(factory));
        assertEq(c.organizer, organizer);
        assertEq(c.deposit, DEP);
        assertEq(c.capacity, 7);
        assertEq(c.cancelDeadline, CANCEL_AT);
        assertEq(c.startTime, START_AT);
        assertEq(c.endTime, END_AT);
        assertEq(uint8(c.mode), uint8(PayoutMode.Charity));
        assertEq(c.charity, charity);
        assertEq(c.treasury, treasury);
        assertEq(c.feeBps, 500);
        assertEq(c.metadataURI, "ipfs://meta");
        assertEq(c.checkinSigner, signer);
    }

    function test_Registry_EventsByOrganizerAndPagination() public {
        address other = makeAddr("other");
        (, address v1) = _create(_params(PayoutMode.SplitAttendees, 5));
        vm.prank(other);
        (uint256 id2, address v2) = factory.createEvent(_params(PayoutMode.OrganizerCover, 5));
        (uint256 id3, address v3) = _create(_params(PayoutMode.SplitAttendees, 5));
        assertEq(id2, 2);
        assertEq(id3, 3);

        uint256[] memory mine = factory.eventsByOrganizer(organizer);
        assertEq(mine.length, 2);
        assertEq(mine[0], 1);
        assertEq(mine[1], 3);
        assertEq(factory.eventsByOrganizer(other).length, 1);
        assertEq(factory.eventsByOrganizer(stranger).length, 0);
        assertEq(factory.organizerOf(2), other);

        address[] memory all = factory.getEventIds(0, 10);
        assertEq(all.length, 3);
        assertEq(all[0], v1);
        assertEq(all[1], v2);
        assertEq(all[2], v3);

        address[] memory page = factory.getEventIds(1, 1);
        assertEq(page.length, 1);
        assertEq(page[0], v2);

        address[] memory tail = factory.getEventIds(2, 100);
        assertEq(tail.length, 1);
        assertEq(tail[0], v3);

        assertEq(factory.getEventIds(3, 10).length, 0);
        assertEq(factory.getEventIds(0, 0).length, 0);
        assertEq(factory.getEventIds(99, 1).length, 0);
    }

    function test_Vault_StandaloneRejectsInvalidConfig() public {
        SeatVault.EventParams memory ep = SeatVault.EventParams({
            deposit: 0,
            capacity: 5,
            cancelDeadline: CANCEL_AT,
            startTime: START_AT,
            endTime: END_AT,
            checkinSigner: signer,
            mode: PayoutMode.SplitAttendees,
            charity: address(0),
            metadataURI: ""
        });
        vm.expectRevert(SeatVault.InvalidConfiguration.selector);
        new SeatVault(IERC20(address(usdc)), organizer, treasury, 500, ep);
        ep.deposit = DEP;
        vm.expectRevert(SeatVault.InvalidConfiguration.selector);
        new SeatVault(IERC20(address(usdc)), address(0), treasury, 500, ep);
        vm.expectRevert(SeatVault.InvalidConfiguration.selector);
        new SeatVault(IERC20(address(usdc)), organizer, treasury, 1001, ep);
        SeatVault ok = new SeatVault(IERC20(address(usdc)), organizer, treasury, 1000, ep);
        assertEq(ok.factory(), address(this));
    }
}
