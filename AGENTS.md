# SeatLock

> Built with Arc Studio - money-powered apps in minutes

Project memory for agents and developers.

## What This App Does

Refundable attendance and booking stake in USDC on Arc. Organizers create an event (one `SeatVault` per event via `EventFactory`), attendees stake a deposit, check in at the door with a rotating QR, and get 100% back. No-show deposits are split among attendees, paid to the organizer, or sent to a charity address (locked at creation).

## Tech Stack

- Frontend: React 18, Vite, TypeScript, Tailwind CSS (Arc Light design, glass cards)
- Web3: wagmi v2, viem v2, ConnectKit
- Contracts: Solidity 0.8.28 + Foundry, OpenZeppelin 5.6.1. Sources in `contracts/`, tests in `contracts/test/*.t.sol` (121 tests). `bun run contracts:build`, `bun run contracts:test`.
- Chain: Arc Testnet (5042002). USDC ERC-20 at `0x3600000000000000000000000000000000000000` (6 decimals, also native gas). Read facts from `@/onchain-facts`.
- QR: `qrcode.react` (render), `jsqr` (camera scan)

## Key Files

- `contracts/EventFactory.sol`, `contracts/SeatVault.sol`: protocol
- `contracts/script/DeploySeatLock.s.sol`: deploy script (keystore, no inline keys)
- `src/lib/abi.ts`: ABIs and enums mirrored from the contracts (keep in sync)
- `src/lib/merkle.ts`: OpenZeppelin-compatible sorted-pair Merkle tree
- `src/lib/checkin.ts`: QR payload formats, EIP-712 types, localStorage helpers
- `src/components/`: Home, CreateEvent, EventPage, AttendeeActions, PassPanel, ClaimPanel, Manage, Scan, QrScanner
- `src/lib/router.tsx`: tiny path router (`/`, `/create`, `/e/:vault`, `/e/:vault/manage`, `/e/:vault/scan`)

## Decisions

- Deployed on Arc Testnet: `EventFactory` at `0x4e4d3465e83c812684e4a31726faa4d475c3e41d` (tx `0x670a439e25049eda1f2cd32114416dd853c3b6023c3b0606d0ed256b5f64b017`). Owner is the shared platform deployer wallet (not controllable by the project owner), treasury is zero so the protocol fee is off. `VITE_FACTORY_ADDRESS` in `.env` points to it. For a factory you control, redeploy with `contracts/script/DeploySeatLock.s.sol`.
- Check-in: attendee signs one Session message with their wallet, a session key signs the rotating presence QR; the reception device verifies it and signs an EIP-712 `CheckIn(attendee, checkedInAt)` receipt with the vault's check-in signer. The receipt works on-chain as an anti-omission claim for 48 hours after finalize.
- Settlement opens 72 hours after finalize (48h receipt window + 24h overlap reconciliation).
- Zero-attendance finalize is rejected on purpose: such an event is void and everyone uses `emergencyWithdraw` after 48h.
- Protocol fee applies only to slashed deposits and is disabled when the factory treasury is zero.
- The attendee list is published off-chain by the organizer (JSON); the app verifies it against the on-chain Merkle root.

## Security review status

Two review rounds and Slither done in Arc Studio. No independent third-party audit. Do not use with real funds before one.

## To Run

```bash
bun install
bun run dev
```
