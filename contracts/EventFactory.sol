// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {SeatVault, PayoutMode} from "./SeatVault.sol";

/// @title SeatLock event factory
/// @notice Deploys and indexes isolated USDC attendance-stake vaults.
/// @dev Fee policy changes apply only to future vaults. Token amounts are expressed
/// in USDC base units (6 decimals). The token address is supplied, never hardcoded.
contract EventFactory is Ownable2Step {
    struct CreateParams {
        uint96 deposit;
        uint32 capacity;
        uint64 cancelDeadline;
        uint64 startTime;
        uint64 endTime;
        address checkinSigner;
        PayoutMode mode;
        address charity;
        string metadataURI;
    }

    uint16 public constant MAX_FEE_BPS = 1000;
    IERC20 public immutable usdc;
    address public treasury;
    uint16 public protocolFeeBps;
    uint256 public eventCount;
    mapping(uint256 eventId => address vault) public vaultOf;
    mapping(uint256 eventId => address organizer) public organizerOf;
    mapping(address organizer => uint256[] eventIds) private _eventsByOrganizer;

    error InvalidToken();
    error FeeTooHigh();
    error InvalidDeposit();
    error InvalidCapacity();
    error InvalidSchedule();
    error InvalidCheckinSigner();
    error InvalidCharity();
    error MetadataTooLong();

    event TreasuryChanged(address indexed oldTreasury, address indexed newTreasury);
    event ProtocolFeeBpsChanged(uint16 oldFeeBps, uint16 newFeeBps);
    event EventCreated(
        uint256 indexed eventId,
        address indexed vault,
        address indexed organizer,
        uint96 deposit,
        uint32 capacity,
        uint64 cancelDeadline,
        uint64 startTime,
        uint64 endTime,
        PayoutMode mode
    );

    /// @notice Initializes the USDC asset, two-step owner and future-event fee policy.
    /// @param usdc_ USDC ERC-20; must support EIP-2612 for the permit booking route.
    /// @param owner_ Initial owner (subsequent ownership transfers require acceptance).
    /// @param treasury_ Protocol fee recipient; zero disables fees on newly created events.
    /// @param protocolFeeBps_ Protocol share of forfeitures, capped at 10%.
    constructor(IERC20 usdc_, address owner_, address treasury_, uint16 protocolFeeBps_)
        Ownable(owner_)
    {
        if (address(usdc_) == address(0)) revert InvalidToken();
        if (protocolFeeBps_ > MAX_FEE_BPS) revert FeeTooHigh();
        usdc = usdc_;
        treasury = treasury_;
        protocolFeeBps = protocolFeeBps_;
        emit TreasuryChanged(address(0), treasury_);
        emit ProtocolFeeBpsChanged(0, protocolFeeBps_);
    }

    /// @notice Sets the treasury for future events only; zero disables their fees.
    function setTreasury(address newTreasury) external onlyOwner {
        address oldTreasury = treasury;
        treasury = newTreasury;
        emit TreasuryChanged(oldTreasury, newTreasury);
    }

    /// @notice Sets the protocol fee for future events only, with a 10% maximum.
    function setProtocolFeeBps(uint16 newFeeBps) external onlyOwner {
        if (newFeeBps > MAX_FEE_BPS) revert FeeTooHigh();
        uint16 oldFeeBps = protocolFeeBps;
        protocolFeeBps = newFeeBps;
        emit ProtocolFeeBpsChanged(oldFeeBps, newFeeBps);
    }

    /// @notice Creates an event organized by the caller with immutable payout terms.
    /// @return eventId Monotonically increasing ID starting at 1.
    /// @return vault Address of the newly deployed event-specific SeatVault.
    function createEvent(CreateParams calldata p) external returns (uint256 eventId, address vault) {
        _validate(p);
        SeatVault.EventParams memory terms = SeatVault.EventParams({
            deposit: p.deposit,
            capacity: p.capacity,
            cancelDeadline: p.cancelDeadline,
            startTime: p.startTime,
            endTime: p.endTime,
            checkinSigner: p.checkinSigner,
            mode: p.mode,
            charity: p.charity,
            metadataURI: p.metadataURI
        });
        vault = address(new SeatVault(usdc, msg.sender, treasury, protocolFeeBps, terms));
        eventId = ++eventCount;
        vaultOf[eventId] = vault;
        organizerOf[eventId] = msg.sender;
        _eventsByOrganizer[msg.sender].push(eventId);
        emit EventCreated(
            eventId, vault, msg.sender, p.deposit, p.capacity,
            p.cancelDeadline, p.startTime, p.endTime, p.mode
        );
    }

    /// @notice Returns all event IDs created by an organizer, in creation order.
    function eventsByOrganizer(address organizer) external view returns (uint256[] memory) {
        return _eventsByOrganizer[organizer];
    }

    /// @notice Returns vault addresses in creation order (despite the historical function name).
    /// @param offset Zero-based event offset: zero begins with event ID 1.
    /// @param limit Maximum number of addresses; out-of-range offsets return an empty array.
    function getEventIds(uint256 offset, uint256 limit) external view returns (address[] memory vaults) {
        uint256 count = eventCount;
        if (offset >= count || limit == 0) return new address[](0);
        uint256 size = count - offset;
        if (limit < size) size = limit;
        vaults = new address[](size);
        for (uint256 i; i < size; ++i) {
            vaults[i] = vaultOf[offset + i + 1];
        }
    }

    function _validate(CreateParams calldata p) private view {
        if (p.deposit == 0) revert InvalidDeposit();
        if (p.capacity == 0 || p.capacity > 5000) revert InvalidCapacity();
        if (
            block.timestamp >= p.cancelDeadline || p.cancelDeadline > p.startTime ||
            p.startTime >= p.endTime || uint256(p.endTime) - p.startTime > 7 days
        ) revert InvalidSchedule();
        if (p.checkinSigner == address(0)) revert InvalidCheckinSigner();
        if (p.mode == PayoutMode.Charity ? p.charity == address(0) : p.charity != address(0)) {
            revert InvalidCharity();
        }
        if (bytes(p.metadataURI).length > 2048) revert MetadataTooLong();
    }
}
