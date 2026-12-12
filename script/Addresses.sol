// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

/// @notice Canonical Safe v1.4.1 deployments (the same addresses on every chain that has them).
library SafeAddresses {
    address internal constant PROXY_FACTORY = 0x4e1DCf7AD4e460CfD30791CCC4F9c8a4f820ec67;
    address internal constant SINGLETON_L2 = 0x29fcB43b46531BcA003ddC8FCB67FFE91900C762;
    address internal constant FALLBACK_HANDLER = 0xfd0732Dc9E303f09fCEf3a7388Ad10A83459Ec99;
    address internal constant MULTI_SEND = 0x38869bf66a61cF6bDB996A6aE40D5853Fd43B526;
    address internal constant CREATE_CALL = 0x9b35Af71d77eaf8d7e40252370304687390A1A52;
}

/// @notice Sepolia. The USDT is Aave's own test token, minted by anyone from Aave's faucet.
library SepoliaAddresses {
    uint256 internal constant CHAIN_ID = 11155111;
    address internal constant USDT = 0xaA8E23Fb1079EA71e0a56F48a2aA51851D8433D0;
    address internal constant AAVE_FAUCET = 0xC959483DBa39aa9E78757139af0e9a2EDEb3f42D;
}

interface ISafe {
    function setup(
        address[] calldata owners,
        uint256 threshold,
        address to,
        bytes calldata data,
        address fallbackHandler,
        address paymentToken,
        uint256 payment,
        address payable paymentReceiver
    ) external;

    function execTransaction(
        address to,
        uint256 value,
        bytes calldata data,
        uint8 operation,
        uint256 safeTxGas,
        uint256 baseGas,
        uint256 gasPrice,
        address gasToken,
        address payable refundReceiver,
        bytes memory signatures
    ) external payable returns (bool);

    function getOwners() external view returns (address[] memory);
    function getThreshold() external view returns (uint256);
    function nonce() external view returns (uint256);
}

interface ISafeProxyFactory {
    function createProxyWithNonce(address singleton, bytes memory initializer, uint256 saltNonce)
        external
        returns (address proxy);
}

interface IMultiSend {
    function multiSend(bytes memory transactions) external payable;
}

interface ICreateCall {
    function performCreate(uint256 value, bytes memory deploymentData) external returns (address newContract);
}
