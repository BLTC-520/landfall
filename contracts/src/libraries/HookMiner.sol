// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @title HookMiner
/// @notice CREATE2 salt search so a hook lands on an address whose low 14 bits equal the
///         permission bitmap v4 will inspect (PRD §6.2).
/// @dev Vendored rather than pulled from v4-periphery — see `BaseHook` for the same reasoning.
library HookMiner {
    /// @dev v4 inspects the low 14 bits of the hook address.
    uint160 internal constant FLAG_MASK = uint160((1 << 14) - 1);

    /// @dev 2^14 = 16 384 possible low-bit patterns, so a hit is expected within ~16 k attempts.
    ///      The bound is 10× that, which makes an exhausted search a real bug rather than luck.
    uint256 internal constant MAX_LOOP = 200_000;

    error SaltNotFound();

    /// @param deployer The account or factory that will execute CREATE2.
    /// @param flags The required low-bit pattern (e.g. 0x10CC for Landfall).
    /// @param creationCode `type(Contract).creationCode`.
    /// @param constructorArgs abi-encoded constructor arguments.
    function find(address deployer, uint160 flags, bytes memory creationCode, bytes memory constructorArgs)
        internal
        view
        returns (address hookAddress, bytes32 salt)
    {
        bytes32 initCodeHash = keccak256(abi.encodePacked(creationCode, constructorArgs));
        for (uint256 i; i < MAX_LOOP; ++i) {
            hookAddress = computeAddress(deployer, bytes32(i), initCodeHash);
            if (uint160(hookAddress) & FLAG_MASK == flags && hookAddress.code.length == 0) {
                return (hookAddress, bytes32(i));
            }
        }
        revert SaltNotFound();
    }

    function computeAddress(address deployer, bytes32 salt, bytes32 initCodeHash)
        internal
        pure
        returns (address)
    {
        return address(uint160(uint256(keccak256(abi.encodePacked(bytes1(0xFF), deployer, salt, initCodeHash)))));
    }
}
