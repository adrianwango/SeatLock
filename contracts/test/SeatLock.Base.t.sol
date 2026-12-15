// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Permit} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Permit.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {Nonces} from "@openzeppelin/contracts/utils/Nonces.sol";
import {EventFactory} from "../EventFactory.sol";
import {SeatVault, PayoutMode} from "../SeatVault.sol";

/// @dev Minimal USDC mock: 6 decimals, open mint, EIP-2612 permit with domain ("USDC", "2").
contract MockUSDC is ERC20("USD Coin", "USDC"), EIP712("USDC", "2"), Nonces, IERC20Permit {
    bytes32 private constant PERMIT_TYPEHASH =
        keccak256("Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)");

    function decimals() public pure override returns (uint8) {
        return 6;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function permit(address owner, address spender, uint256 value, uint256 deadline, uint8 v, bytes32 r, bytes32 s)
        external
    {
        require(block.timestamp <= deadline, "permit expired");
        bytes32 structHash = keccak256(abi.encode(PERMIT_TYPEHASH, owner, spender, value, _useNonce(owner), deadline));
        address recovered = ECDSA.recover(_hashTypedDataV4(structHash), v, r, s);
        require(recovered == owner, "bad permit sig");
        _approve(owner, spender, value);
    }

    function nonces(address o) public view override(IERC20Permit, Nonces) returns (uint256) {
        return super.nonces(o);
    }

    function DOMAIN_SEPARATOR() external view returns (bytes32) {
        return _domainSeparatorV4();
    }
}

/// @dev Sorted-pair Merkle tree builder (OpenZeppelin MerkleProof compatible).
abstract contract MerkleHelper {
    function _pair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encodePacked(a, b)) : keccak256(abi.encodePacked(b, a));
    }

    function _leafOf(address a) internal pure returns (bytes32) {
        return keccak256(bytes.concat(keccak256(abi.encode(a))));
    }

    function _merkle(bytes32[] memory leaves, uint256 idx) internal pure returns (bytes32 root, bytes32[] memory proof) {
        bytes32[] memory tmp = new bytes32[](16);
        uint256 plen;
        uint256 i = idx;
        bytes32[] memory level = leaves;
        while (level.length > 1) {
            uint256 n = level.length;
            bytes32[] memory next = new bytes32[]((n + 1) / 2);
            for (uint256 j; j < next.length; ++j) {
                uint256 l = 2 * j;
                next[j] = l + 1 < n ? _pair(level[l], level[l + 1]) : level[l];
            }
            if ((i ^ 1) < n) tmp[plen++] = level[i ^ 1];
            i /= 2;
            level = next;
        }
        root = level[0];
        proof = new bytes32[](plen);
        for (uint256 k; k < plen; ++k) proof[k] = tmp[k];
    }
}

abstract contract SeatLockBase is Test, MerkleHelper {
    uint256 internal constant T0 = 1_000_000;
    uint96 internal constant DEP = 100e6;
    uint64 internal constant CANCEL_AT = uint64(T0 + 1 days);
    uint64 internal constant START_AT = uint64(T0 + 2 days);
    uint64 internal constant END_AT = uint64(T0 + 2 days + 4 hours);
    uint256 internal constant NUSERS = 40;
    uint256 internal constant MINT = 1_000_000e6;

    MockUSDC internal usdc;
    EventFactory internal factory;
    SeatVault internal vault;

    address internal admin = makeAddr("admin");
    address internal treasury = makeAddr("treasury");
    address internal organizer = makeAddr("organizer");
    address internal charity = makeAddr("charity");
    address internal stranger = makeAddr("stranger");
    address internal signer;
    uint256 internal signerPk;
    address[] internal users;

    function setUp() public virtual {
        vm.warp(T0);
        usdc = new MockUSDC();
        (signer, signerPk) = makeAddrAndKey("signer");
        factory = new EventFactory(IERC20(address(usdc)), admin, treasury, 500);
        for (uint256 i; i < NUSERS; ++i) {
            users.push(makeAddr(string.concat("user", vm.toString(i))));
        }
    }

    function _params(PayoutMode mode, uint32 cap) internal view returns (EventFactory.CreateParams memory p) {
        p = EventFactory.CreateParams({
            deposit: DEP,
            capacity: cap,
            cancelDeadline: CANCEL_AT,
            startTime: START_AT,
            endTime: END_AT,
            checkinSigner: signer,
            mode: mode,
            charity: mode == PayoutMode.Charity ? charity : address(0),
            metadataURI: "ipfs://meta"
        });
    }

    /// @dev Deploys a vault via the factory as `organizer`, funds + approves every user.
    function _newVault(PayoutMode mode, uint32 cap) internal {
        vm.prank(organizer);
        (, address v) = factory.createEvent(_params(mode, cap));
        vault = SeatVault(v);
        for (uint256 i; i < NUSERS; ++i) {
            usdc.mint(users[i], MINT);
            vm.prank(users[i]);
            usdc.approve(v, type(uint256).max);
        }
    }

    function _reg(uint256 i) internal {
        vm.prank(users[i]);
        vault.register();
    }

    function _regN(uint256 n) internal {
        for (uint256 i; i < n; ++i) _reg(i);
    }

    function _join(uint256 i) internal {
        vm.prank(users[i]);
        vault.joinWaitlist();
    }

    function _status(address a) internal view returns (SeatVault.Status) {
        return vault.seatOf(a).status;
    }

    function _leaves(uint256 n) internal view returns (bytes32[] memory l) {
        l = new bytes32[](n);
        for (uint256 i; i < n; ++i) l[i] = _leafOf(users[i]);
    }

    function _proof(uint256 listed, uint256 idx) internal view returns (bytes32[] memory p) {
        (, p) = _merkle(_leaves(listed), idx);
    }

    /// @dev Warps to endTime + 1 and finalizes with a tree over users[0..listed).
    function _finalizeListed(uint256 listed, uint32 attended) internal returns (bytes32 root) {
        vm.warp(END_AT + 1);
        (root,) = _merkle(_leaves(listed), 0);
        vm.prank(organizer);
        vault.finalize(root, attended);
    }

    function _claim(uint256 listed, uint256 idx) internal {
        bytes32[] memory p = _proof(listed, idx);
        vm.prank(users[idx]);
        vault.claim(p);
    }

    function _sign(uint256 pk, address who, uint64 ts) internal view returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, vault.checkInDigest(who, ts));
        return abi.encodePacked(r, s, v);
    }

    function _receipt(uint256 idx) internal {
        bytes memory sig = _sign(signerPk, users[idx], START_AT);
        vm.prank(users[idx]);
        vault.claimWithReceipt(START_AT, sig);
    }

    function _toSettle() internal {
        vm.warp(uint256(vault.finalizedAt()) + 72 hours + 1);
    }

    function _permit(uint256 pk, address o, address spender, uint256 value, uint256 dl)
        internal
        view
        returns (uint8 v, bytes32 r, bytes32 s)
    {
        bytes32 sh = keccak256(
            abi.encode(
                keccak256("Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)"),
                o, spender, value, usdc.nonces(o), dl
            )
        );
        bytes32 d = keccak256(abi.encodePacked("\x19\x01", usdc.DOMAIN_SEPARATOR(), sh));
        (v, r, s) = vm.sign(pk, d);
    }
}
