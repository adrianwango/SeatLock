// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Permit} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Permit.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {SignatureChecker} from "@openzeppelin/contracts/utils/cryptography/SignatureChecker.sol";
import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";

/// @notice Disposition of forfeited attendance stakes after protocol fees.
enum PayoutMode { SplitAttendees, OrganizerCover, Charity }

/// @title SeatLock event stake vault
/// @notice Holds refundable USDC stakes for one event. Amounts are in USDC base units (6 decimals).
/// @dev Assumes the configured token is standard, non-rebasing, non-fee-on-transfer USDC.
/// Solvency: waitlist deposits remain fully reserved. After finalization, at most
/// min(declaredAttended + receiptClaims, registeredAtFinalize) distinct accounts can
/// claim deposits or bonuses, because claims consume Registered status and Merkle
/// claims are capped. Settlement reserves that many deposits and allocates only the
/// remainder. Thus total payouts never exceed total deposits, including refunds.
/// Unclaimed deposits, bonuses, waitlist refunds and pending payouts never expire;
/// there is no sweep or organizer pool withdrawal. Receipt signers are trusted to
/// attest attendance; the contract validates signatures, not physical presence.
contract SeatVault is EIP712, ReentrancyGuard {
    using SafeERC20 for IERC20;

    enum Status { None, Registered, Waitlisted, Cancelled, Claimed }
    enum Phase { Open, CancelClosed, Live, Ended, Finalized, Settled, Cancelled, EmergencyOpen }

    struct Seat {
        Status status;
        bool bonusClaimed;
        address prev;
        address next;
    }

    /// @notice Event-specific constructor parameters, shared in shape with factory CreateParams.
    struct EventParams {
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

    /// @notice Complete event configuration; factory fee changes cannot alter these terms.
    struct Config {
        IERC20 usdc;
        address factory;
        address organizer;
        uint96 deposit;
        uint32 capacity;
        uint64 cancelDeadline;
        uint64 startTime;
        uint64 endTime;
        PayoutMode mode;
        address charity;
        address treasury;
        uint16 feeBps;
        string metadataURI;
        address checkinSigner;
    }

    uint256 public constant FINALIZE_GRACE = 48 hours;
    uint256 public constant DISPUTE_WINDOW = 48 hours;
    uint256 public constant CHECKIN_EARLY = 30 minutes;
    /// @notice Extra time after the receipt window in which overlaps can be reconciled
    /// before settle() becomes callable, so a late receipt claim can never race settlement.
    uint256 public constant RECONCILE_GRACE = 24 hours;
    bytes32 public constant CHECKIN_TYPEHASH = keccak256("CheckIn(address attendee,uint64 checkedInAt)");

    IERC20 public immutable usdc;
    address public immutable factory;
    address public immutable organizer;
    uint96 public immutable deposit;
    uint32 public immutable capacity;
    uint64 public immutable cancelDeadline;
    uint64 public immutable startTime;
    uint64 public immutable endTime;
    PayoutMode public immutable mode;
    address public immutable charity;
    address public immutable treasury;
    uint16 public immutable feeBps;

    string public metadataURI;
    address public checkinSigner;
    uint32 public registeredCount;
    uint32 public registeredAtFinalize;
    address public waitlistHead;
    address public waitlistTail;
    uint256 public waitlistLength;
    bool public finalized;
    bool public cancelledByOrganizer;
    bool public settled;
    bytes32 public merkleRoot;
    uint32 public declaredAttended;
    uint64 public finalizedAt;
    uint256 public bonusPerAttendee;
    /// @notice Merkle attendance slots consumed by direct claims or reconciled receipt claims.
    uint32 public merkleClaims;
    uint32 public receiptClaims;
    mapping(address attendee => bool) public claimedViaReceipt;
    mapping(address attendee => bool) public overlapReconciled;
    mapping(address attendee => Seat) private _seats;
    mapping(address recipient => uint256 amount) public pendingPayout;

    error Unauthorized();
    error InvalidConfiguration();
    error EventUnavailable();
    error InvalidSeatStatus();
    error SeatsFull();
    error SeatsNotFull();
    error CancellationClosed();
    error EmergencyNotOpen();
    error InvalidSigner();
    error FinalizationUnavailable();
    error InvalidAttendedCount();
    error NotFinalized();
    error InvalidProof();
    error MerkleClaimLimitReached();
    error ReceiptWindowClosed();
    error InvalidReceipt();
    error DisputeWindowOpen();
    error AlreadySettled();
    error BonusUnavailable();
    error NoPayout();

    event Registered(address indexed attendee);
    event Cancelled(address indexed attendee);
    event Waitlisted(address indexed attendee);
    event LeftWaitlist(address indexed attendee);
    event SeatPromoted(address indexed attendee);
    event EventCancelled();
    event CheckinSignerChanged(address indexed oldSigner, address indexed newSigner);
    event Finalized(bytes32 root, uint32 attended, uint32 registered);
    event Claimed(address indexed attendee, bool viaReceipt);
    event OverlapReconciled(address indexed attendee);
    event BonusClaimed(address indexed attendee, uint256 amount);
    event Settled(uint256 slashed, uint256 fee, uint256 distributable, uint256 bonusPerAttendee);
    event EmergencyRefund(address indexed attendee);
    event PayoutWithdrawn(address indexed to, uint256 amount);

    /// @notice Locks event terms and snapshots the factory's fee policy.
    /// @dev The deploying factory authenticates organizer identity; standalone deployments
    /// are not part of the factory registry. No USDC address is hardcoded.
    constructor(
        IERC20 usdc_,
        address organizer_,
        address treasury_,
        uint16 feeBps_,
        EventParams memory p
    ) EIP712("SeatLock", "1") {
        if (
            address(usdc_) == address(0) || organizer_ == address(0) ||
            p.deposit == 0 || p.capacity == 0 || p.capacity > 5000 ||
            block.timestamp >= p.cancelDeadline || p.cancelDeadline > p.startTime ||
            p.startTime >= p.endTime || uint256(p.endTime) - p.startTime > 7 days ||
            p.checkinSigner == address(0) || feeBps_ > 1000 ||
            (p.mode == PayoutMode.Charity ? p.charity == address(0) : p.charity != address(0)) ||
            bytes(p.metadataURI).length > 2048
        ) revert InvalidConfiguration();
        usdc = usdc_;
        factory = msg.sender;
        organizer = organizer_;
        treasury = treasury_;
        feeBps = feeBps_;
        deposit = p.deposit;
        capacity = p.capacity;
        cancelDeadline = p.cancelDeadline;
        startTime = p.startTime;
        endTime = p.endTime;
        mode = p.mode;
        charity = p.charity;
        metadataURI = p.metadataURI;
        checkinSigner = p.checkinSigner;
        emit CheckinSignerChanged(address(0), p.checkinSigner);
    }

    modifier onlyOrganizer() {
        if (msg.sender != organizer) revert Unauthorized();
        _;
    }

    /// @notice Books an available seat with one deposit; allowed until startTime.
    function register() external nonReentrant {
        _register(msg.sender);
    }

    /// @notice Books a seat using an EIP-2612 allowance; tolerates a front-run permit.
    /// @dev A failed permit is harmless only if transferFrom can use existing allowance.
    function registerWithPermit(uint256 permitDeadline, uint8 v, bytes32 r, bytes32 s)
        external nonReentrant
    {
        try IERC20Permit(address(usdc)).permit(msg.sender, address(this), deposit, permitDeadline, v, r, s) {}
        catch {}
        _register(msg.sender);
    }

    function _register(address attendee) private {
        if (cancelledByOrganizer || finalized || block.timestamp >= startTime) revert EventUnavailable();
        _requireUnbooked(attendee);
        if (registeredCount >= capacity) revert SeatsFull();
        _seats[attendee].status = Status.Registered;
        ++registeredCount;
        emit Registered(attendee);
        usdc.safeTransferFrom(attendee, address(this), deposit);
    }

    /// @notice Escrows a deposit at the tail of a full event's waitlist, in O(1).
    function joinWaitlist() external nonReentrant {
        if (cancelledByOrganizer || finalized || block.timestamp >= cancelDeadline) revert EventUnavailable();
        _requireUnbooked(msg.sender);
        if (registeredCount < capacity) revert SeatsNotFull();
        Seat storage seat = _seats[msg.sender];
        seat.status = Status.Waitlisted;
        seat.prev = waitlistTail;
        seat.next = address(0);
        if (waitlistTail == address(0)) waitlistHead = msg.sender;
        else _seats[waitlistTail].next = msg.sender;
        waitlistTail = msg.sender;
        ++waitlistLength;
        emit Waitlisted(msg.sender);
        usdc.safeTransferFrom(msg.sender, address(this), deposit);
    }

    /// @notice Leaves the waitlist and receives a full refund, with no time limit.
    function leaveWaitlist() external nonReentrant {
        if (_seats[msg.sender].status != Status.Waitlisted) revert InvalidSeatStatus();
        _unlink(msg.sender);
        _seats[msg.sender].status = Status.Cancelled;
        emit LeftWaitlist(msg.sender);
        usdc.safeTransfer(msg.sender, deposit);
    }

    /// @notice Cancels before the deadline and promotes at most one waitlisted attendee.
    /// @dev Promotion neither transfers funds nor calls the promoted attendee.
    function cancel() external nonReentrant {
        if (_seats[msg.sender].status != Status.Registered) revert InvalidSeatStatus();
        if (finalized || block.timestamp >= cancelDeadline) revert CancellationClosed();
        if (cancelledByOrganizer) revert EventUnavailable();
        _seats[msg.sender].status = Status.Cancelled;
        --registeredCount;
        emit Cancelled(msg.sender);
        address promoted = waitlistHead;
        if (promoted != address(0)) {
            _unlink(promoted);
            _seats[promoted].status = Status.Registered;
            ++registeredCount;
            emit SeatPromoted(promoted);
        }
        usdc.safeTransfer(msg.sender, deposit);
    }

    /// @notice Cancels the event before it starts, enabling full individual refunds.
    function cancelEvent() external onlyOrganizer {
        if (cancelledByOrganizer || finalized || block.timestamp >= startTime) revert EventUnavailable();
        cancelledByOrganizer = true;
        emit EventCancelled();
    }

    /// @notice Refunds a registered or waitlisted caller if cancelled or finalization expired.
    /// @dev This single entry point also serves as the organizer-cancellation refund.
    /// Waitlisted callers may alternatively use leaveWaitlist at any time.
    /// Zero-attendance events are treated as void and cannot be finalized: all
    /// registered and waitlisted attendees can withdraw after FINALIZE_GRACE expires.
    function emergencyWithdraw() external nonReentrant {
        if (!cancelledByOrganizer && (finalized || block.timestamp <= uint256(endTime) + FINALIZE_GRACE)) {
            revert EmergencyNotOpen();
        }
        Status status = _seats[msg.sender].status;
        if (status == Status.Registered) --registeredCount;
        else if (status == Status.Waitlisted) _unlink(msg.sender);
        else revert InvalidSeatStatus();
        _seats[msg.sender].status = Status.Cancelled;
        emit EmergencyRefund(msg.sender);
        usdc.safeTransfer(msg.sender, deposit);
    }

    /// @notice Changes the trusted receipt signer until the check-in window opens.
    /// @dev Frozen from startTime - CHECKIN_EARLY so every receipt that can be issued
    /// is verified against the signer that was in force when it was issued.
    function setCheckinSigner(address newSigner) external onlyOrganizer {
        if (block.timestamp + CHECKIN_EARLY >= startTime) revert EventUnavailable();
        if (newSigner == address(0)) revert InvalidSigner();
        address oldSigner = checkinSigner;
        checkinSigner = newSigner;
        emit CheckinSignerChanged(oldSigner, newSigner);
    }

    /// @notice EIP-712 digest for CheckIn(address attendee,uint64 checkedInAt).
    /// @dev EIP712.eip712Domain() exposes the domain, including this vault's address.
    function checkInDigest(address attendee, uint64 checkedInAt) public view returns (bytes32) {
        return _hashTypedDataV4(keccak256(abi.encode(CHECKIN_TYPEHASH, attendee, checkedInAt)));
    }

    /// @notice Publishes attendance and freezes the registered pool during the grace period.
    /// @dev The organizer attests the attendee list. Honest attendees who checked in
    /// are protected by a valid signer receipt claimed within the dispute window.
    /// An organizer who never checks anyone in can still finalize a tiny list;
    /// OrganizerCover therefore requires trusting the organizer, while SplitAttendees
    /// and Charity are the trust-minimized modes.
    /// attendedCount must be positive: a zero-attendance event is treated as void,
    /// remains unfinalized, and everyone can emergencyWithdraw after FINALIZE_GRACE.
    function finalize(bytes32 root, uint32 attendedCount) external onlyOrganizer {
        if (
            finalized || cancelledByOrganizer || block.timestamp <= endTime ||
            block.timestamp > uint256(endTime) + FINALIZE_GRACE
        ) revert FinalizationUnavailable();
        if (attendedCount == 0 || attendedCount > registeredCount) revert InvalidAttendedCount();
        finalized = true;
        merkleRoot = root;
        declaredAttended = attendedCount;
        registeredAtFinalize = registeredCount;
        finalizedAt = uint64(block.timestamp);
        emit Finalized(root, attendedCount, registeredCount);
    }

    /// @notice Claims exactly one deposit using the finalized sorted-pair Merkle tree.
    /// @dev Leaves are keccak256(bytes.concat(keccak256(abi.encode(attendee)))).
    /// Claims remain open forever; bonuses are always claimed separately.
    function claim(bytes32[] calldata proof) external nonReentrant {
        _requireClaimable(msg.sender);
        if (merkleClaims >= declaredAttended) revert MerkleClaimLimitReached();
        bytes32 leaf = keccak256(bytes.concat(keccak256(abi.encode(msg.sender))));
        if (!MerkleProof.verifyCalldata(proof, merkleRoot, leaf)) revert InvalidProof();
        _seats[msg.sender].status = Status.Claimed;
        ++merkleClaims;
        emit Claimed(msg.sender, false);
        usdc.safeTransfer(msg.sender, deposit);
    }

    /// @notice Claims an omitted attendee's deposit with an EOA or ERC-1271 receipt.
    /// @dev Receipt claims include the exact dispute-window endpoint; settlement is later.
    function claimWithReceipt(uint64 checkedInAt, bytes calldata signature) external nonReentrant {
        _requireClaimable(msg.sender);
        if (block.timestamp < finalizedAt || block.timestamp > uint256(finalizedAt) + DISPUTE_WINDOW) {
            revert ReceiptWindowClosed();
        }
        // Addition in uint256 avoids underflow when startTime is less than CHECKIN_EARLY.
        if (uint256(checkedInAt) + CHECKIN_EARLY < startTime || checkedInAt > endTime) revert InvalidReceipt();
        if (!SignatureChecker.isValidSignatureNow(checkinSigner, checkInDigest(msg.sender, checkedInAt), signature)) {
            revert InvalidReceipt();
        }
        _seats[msg.sender].status = Status.Claimed;
        claimedViaReceipt[msg.sender] = true;
        ++receiptClaims;
        emit Claimed(msg.sender, true);
        usdc.safeTransfer(msg.sender, deposit);
    }

    /// @notice Removes double counting for a Merkle-listed receipt claimant; anyone may call.
    /// @dev Must be called before settle() (including settlement via claimBonus()).
    /// The frontend, organizer or bots should call this during the dispute window.
    /// Uses the same double-hashed attendee leaf as claim(). The attendee remains
    /// Claimed and eligible for claimBonus(), but cannot claim another deposit.
    /// Consumes a Merkle claim slot so reconciliation cannot increase the number
    /// of paid attendees beyond min(declaredAttended + receiptClaims, registeredAtFinalize).
    function reconcileOverlap(address attendee, bytes32[] calldata proof) external {
        if (!finalized) revert NotFinalized();
        if (settled) revert AlreadySettled();
        if (
            _seats[attendee].status != Status.Claimed ||
            !claimedViaReceipt[attendee] || overlapReconciled[attendee]
        ) revert InvalidSeatStatus();
        if (merkleClaims >= declaredAttended) revert MerkleClaimLimitReached();
        bytes32 leaf = keccak256(bytes.concat(keccak256(abi.encode(attendee))));
        if (!MerkleProof.verifyCalldata(proof, merkleRoot, leaf)) revert InvalidProof();
        overlapReconciled[attendee] = true;
        ++merkleClaims;
        --receiptClaims;
        emit OverlapReconciled(attendee);
    }

    /// @notice Allocates forfeitures once, strictly after the receipt dispute window.
    /// @dev Does not transfer USDC. A blocked payout recipient cannot prevent settlement.
    function settle() external nonReentrant {
        _settle();
    }

    function _settle() private {
        if (!finalized) revert NotFinalized();
        if (settled) revert AlreadySettled();
        if (block.timestamp <= uint256(finalizedAt) + DISPUTE_WINDOW + RECONCILE_GRACE) revert DisputeWindowOpen();
        uint256 attended = uint256(declaredAttended) + receiptClaims;
        if (attended > registeredAtFinalize) attended = registeredAtFinalize;
        uint256 slashed = (uint256(registeredAtFinalize) - attended) * deposit;
        uint256 fee = treasury == address(0) ? 0 : slashed * feeBps / 10_000;
        uint256 distributable = slashed - fee;
        settled = true;
        if (fee != 0) pendingPayout[treasury] += fee;
        if (mode == PayoutMode.OrganizerCover) {
            pendingPayout[organizer] += distributable;
        } else if (mode == PayoutMode.Charity) {
            pendingPayout[charity] += distributable;
        } else {
            // finalize requires declaredAttended > 0, so attended is never zero.
            bonusPerAttendee = distributable / attended;
            pendingPayout[organizer] += distributable - bonusPerAttendee * attended;
        }
        emit Settled(slashed, fee, distributable, bonusPerAttendee);
    }

    /// @notice Claims the separate split-mode bonus after claiming the deposit.
    function claimBonus() external nonReentrant {
        Seat storage seat = _seats[msg.sender];
        if (mode != PayoutMode.SplitAttendees || seat.status != Status.Claimed || seat.bonusClaimed) {
            revert BonusUnavailable();
        }
        if (!settled) _settle();
        seat.bonusClaimed = true;
        uint256 amount = bonusPerAttendee;
        emit BonusClaimed(msg.sender, amount);
        if (amount != 0) usdc.safeTransfer(msg.sender, amount);
    }

    /// @notice Withdraws only the caller's accrued fee, charity proceeds or organizer share.
    function withdrawPayout() external nonReentrant {
        uint256 amount = pendingPayout[msg.sender];
        if (amount == 0) revert NoPayout();
        pendingPayout[msg.sender] = 0;
        emit PayoutWithdrawn(msg.sender, amount);
        usdc.safeTransfer(msg.sender, amount);
    }

    /// @notice Returns all immutable terms and current descriptive/signing configuration.
    function getConfig() external view returns (Config memory c) {
        c.usdc = usdc;
        c.factory = factory;
        c.organizer = organizer;
        c.deposit = deposit;
        c.capacity = capacity;
        c.cancelDeadline = cancelDeadline;
        c.startTime = startTime;
        c.endTime = endTime;
        c.mode = mode;
        c.charity = charity;
        c.treasury = treasury;
        c.feeBps = feeBps;
        c.metadataURI = metadataURI;
        c.checkinSigner = checkinSigner;
    }

    /// @notice Returns aggregate live accounting in one frontend call.
    function getState() external view returns (
        uint32 registeredCount_, uint256 waitlistLength_, bool finalized_,
        bool cancelledByOrganizer_, bool settled_, bytes32 merkleRoot_,
        uint32 declaredAttended_, uint64 finalizedAt_, uint256 bonusPerAttendee_,
        uint32 merkleClaims_, uint32 receiptClaims_
    ) {
        return (
            registeredCount, waitlistLength, finalized, cancelledByOrganizer, settled,
            merkleRoot, declaredAttended, finalizedAt, bonusPerAttendee, merkleClaims, receiptClaims
        );
    }

    /// @notice Returns the attendee's status, bonus marker and waitlist links.
    function seatOf(address attendee) external view returns (Seat memory) {
        return _seats[attendee];
    }

    /// @notice Returns the current lifecycle phase, with cancellation taking precedence.
    function phase() external view returns (Phase) {
        if (cancelledByOrganizer) return Phase.Cancelled;
        if (settled) return Phase.Settled;
        if (finalized) return Phase.Finalized;
        if (block.timestamp > uint256(endTime) + FINALIZE_GRACE) return Phase.EmergencyOpen;
        if (block.timestamp > endTime) return Phase.Ended;
        if (block.timestamp >= startTime) return Phase.Live;
        if (block.timestamp >= cancelDeadline) return Phase.CancelClosed;
        return Phase.Open;
    }

    function _requireUnbooked(address attendee) private view {
        Status status = _seats[attendee].status;
        if (status != Status.None && status != Status.Cancelled) revert InvalidSeatStatus();
    }

    function _requireClaimable(address attendee) private view {
        if (!finalized) revert NotFinalized();
        if (_seats[attendee].status != Status.Registered) revert InvalidSeatStatus();
    }

    /// @dev Unlinks exactly one waitlisted account without iteration or external calls.
    function _unlink(address attendee) private {
        Seat storage seat = _seats[attendee];
        address prev = seat.prev;
        address next = seat.next;
        if (prev == address(0)) waitlistHead = next;
        else _seats[prev].next = next;
        if (next == address(0)) waitlistTail = prev;
        else _seats[next].prev = prev;
        seat.prev = address(0);
        seat.next = address(0);
        --waitlistLength;
    }
}
