// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Script, console} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {EventFactory} from "../EventFactory.sol";

/// @notice Deploys the SeatLock EventFactory.
///
/// Env vars:
///   USDC_ADDRESS   - ERC-20 USDC the vaults use (Arc: 0x3600000000000000000000000000000000000000)
///   OWNER          - factory owner (can change treasury and fee for future events only)
///   TREASURY       - protocol fee recipient, or address(0) to disable the fee
///   FEE_BPS        - protocol fee on slashed deposits in basis points (max 1000)
///
/// Example (Arc Testnet; keep the key in an encrypted keystore, never inline):
///   forge script contracts/script/DeploySeatLock.s.sol --rpc-url $ARC_TESTNET_RPC_URL \
///     --account <keystore-name> --broadcast
contract DeploySeatLock is Script {
    function run() external returns (EventFactory factory) {
        address usdc = vm.envAddress("USDC_ADDRESS");
        address owner = vm.envAddress("OWNER");
        address treasury = vm.envOr("TREASURY", address(0));
        uint16 feeBps = uint16(vm.envOr("FEE_BPS", uint256(500)));

        vm.startBroadcast();
        factory = new EventFactory(IERC20(usdc), owner, treasury, feeBps);
        vm.stopBroadcast();

        console.log("EventFactory:", address(factory));
        console.log("Set VITE_FACTORY_ADDRESS to this address in .env");
    }
}
