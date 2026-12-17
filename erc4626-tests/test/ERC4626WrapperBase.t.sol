// SPDX-License-Identifier: GPL-3.0-or-later

pragma solidity ^0.8.24;

import "forge-std/Test.sol";

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import { IERC20Metadata } from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import { IERC4626 } from "@openzeppelin/contracts/interfaces/IERC4626.sol";

interface IVault {
    function getBufferMinimumTotalSupply() external view returns (uint256);

    function getBufferTotalShares(IERC4626 wrappedToken) external view returns (uint256);

    function removeLiquidityFromBuffer(
        IERC4626 wrappedToken,
        uint256 sharesToRemove,
        uint256 minAmountUnderlyingOut,
        uint256 minAmountWrappedOut
    ) external returns (uint256 removedUnderlyingBalanceRaw, uint256 removedWrappedBalanceRaw);
}

interface IBufferRouter {
    function initializeBuffer(
        IERC4626 wrappedToken,
        uint256 exactAmountUnderlyingIn,
        uint256 exactAmountWrappedIn,
        uint256 minIssuedShares
    ) external returns (uint256 issuedShares);

    function addLiquidityToBuffer(
        IERC4626 wrappedToken,
        uint256 maxAmountUnderlyingIn,
        uint256 maxAmountWrappedIn,
        uint256 exactSharesToIssue
    ) external returns (uint256 amountUnderlyingIn, uint256 amountWrappedIn);
}

interface IPermit2 {
    function approve(address token, address spender, uint160 amount, uint48 expiration) external;
}

struct ForkState {
    string network;
    uint256 blockNumber;
}

/**
 * @notice Defines wrapper, underlyingDonor, amountToDonate and other test variables.
 * @param wrapper The address of the ERC4626 token
 * @param underlyingToken The address of the underlying token
 * @param underlyingDonor The address that will donate the underlying tokens
 * @param amountToDonate The amount of underlying tokens to donate
 * @param minDeposit Some ERC4626 protocols require a minimum amount of underlying tokens to deposit
 * @param underlyingToWrappedFactor Some ERC4626 protocols use a different amount of decimals between underlying and
 * the wrapper. This factor scales underlying decimals to wrapper decimals
 * @param skipTime How much time to skip during setup; defaults to 1 day. Tokens that read from an oracle with a
 * tight staleness window may need a smaller value to keep the feed fresh
 * @param initToAddFactor How much liquidity can be added to the buffer on top of the initialized amount, as a
 * multiple of it; defaults to 1000. It forces amountToDonate >= 2 * initToAddFactor * bufferMinimumTotalSupply,
 * so wrappers over supply-capped markets may need a smaller value to fit the cap
 */
struct ERC4626SetupState {
    IERC4626 wrapper;
    IERC20 underlyingToken;
    address underlyingDonor;
    uint256 amountToDonate;
    uint256 minDeposit;
    uint256 underlyingToWrappedFactor;
    bool skipMaxTests;
    uint256 skipTime;
    uint256 initToAddFactor;
}

/**
 * @notice Base fork test for ERC4626 wrappers used in Frontier Finance rehyped pools and buffers.
 * @dev Inherit this contract and implement `_setupFork` and `_setUpForkTestVariables`.
 * Targets Frontier's CREATE2 Vault and BufferRouter deployments (identical addresses across all chains).
 */
abstract contract ERC4626WrapperBaseTest is Test {
    using SafeERC20 for IERC20;

    uint128 internal constant _MAX_UINT128 = type(uint128).max;

    // Identical CREATE2 deployments across Ethereum, Base, Monad, and Sepolia.
    IPermit2 internal constant _PERMIT2 = IPermit2(0x000000000022D473030F116dDEE9F6B43aC78BA3);
    IBufferRouter internal constant _BUFFER_ROUTER = IBufferRouter(0xf921Cc4B31417eED5FD1B82B15B8b5549b605630);
    IVault internal constant _VAULT = IVault(0xFF00009C1A83Ec25434522ef355b99e9a70000FF);

    IBufferRouter internal bufferRouter;
    IVault internal vault;
    IPermit2 internal permit2;

    uint256 internal _bufferMinimumTotalSupply;

    ERC4626SetupState internal $;
    uint256 private userInitialUnderlying;
    uint256 private userInitialShares;

    address internal alice;
    address internal lp;
    address internal user;

    // Tolerance between convert/preview and the actual operation.
    uint256 internal constant TOLERANCE = 2;

    function setUp() public virtual {
        ForkState memory forkState = _setupFork();
        _selectFork(forkState);

        // Read the buffer minimum from the deployed vault so fuzz bounds always track the live contract.
        _bufferMinimumTotalSupply = vault.getBufferMinimumTotalSupply();

        _setupERC4626State();

        (user, ) = makeAddrAndKey("User");
        vm.label(user, "User");
        _initializeWallet(user);

        userInitialUnderlying = $.underlyingToken.balanceOf(user);
        userInitialShares = $.wrapper.balanceOf(user);

        (lp, ) = makeAddrAndKey("lp");
        vm.label(lp, "lp");
        _initializeWallet(lp);
        _setupAllowance(lp);

        (alice, ) = makeAddrAndKey("Alice");
        vm.label(alice, "Alice");
        _initializeWallet(alice);
        _setupAllowance(alice);

        uint256 shares = vault.getBufferTotalShares($.wrapper);
        if (shares > 0) {
            revert("Vault's buffer is already initialized at this block. Pick an earlier fork blockNumber.");
        }

        // Some tokens might have weird interest accrual mechanisms that get reset on transfers.
        // Waiting some time might reveal inconsistencies in these tokens.
        skip($.skipTime);
    }

    function _setupERC4626State() private {
        $ = _setUpForkTestVariables();

        $.underlyingToken = IERC20($.wrapper.asset());

        vm.label(address($.wrapper), "wrapper");
        vm.label(address($.underlyingToken), "underlying");

        if ($.underlyingToken.balanceOf($.underlyingDonor) < 3 * $.amountToDonate) {
            revert("Underlying donor does not have enough liquidity (needs >= 3 * amountToDonate).");
        }

        // Set default values for minimum values and underlyingToWrappedFactor, if they were not set by the test.
        $.minDeposit = $.minDeposit == 0 ? 100 : $.minDeposit;
        $.underlyingToWrappedFactor = $.underlyingToWrappedFactor == 0
            ? 10 ** ($.wrapper.decimals() - IERC20Metadata(address($.underlyingToken)).decimals())
            : $.underlyingToWrappedFactor;
        $.skipTime = $.skipTime == 0 ? 1 days : $.skipTime;
        $.initToAddFactor = $.initToAddFactor == 0 ? 1000 : $.initToAddFactor;
    }

    /**
     * @notice Defines network and blockNumber.
     * @dev Uses a post-deployment default block number if `blockNumber` is 0. Make sure the buffer was not
     * initialized for the ERC4626 token at the chosen block number.
     */
    function _setupFork() internal pure virtual returns (ForkState memory);

    /**
     * @notice Defines wrapper, underlyingDonor, amountToDonate and other test variables.
     * @dev Make sure `underlyingDonor` has at least `3 * amountToDonate` in underlying tokens at the fork block.
     */
    function _setUpForkTestVariables() internal virtual returns (ERC4626SetupState memory erc4626State);

    function testPreConditions() public view {
        assertEq(userInitialUnderlying, $.amountToDonate / 2, "User balance of underlying is wrong.");
        assertEq(userInitialShares, $.wrapper.balanceOf(user), "User balance of shares is wrong.");
    }

    function testTokenParameters() public view {
        assertLe(IERC20Metadata($.wrapper.asset()).decimals(), 18, "Underlying has more than 18 decimals.");
        assertLe($.wrapper.decimals(), 18, "Wrapper has more than 18 decimals.");
    }

    function testMaxDepositNonZeroForVaultAddress() public {
        vm.skip($.skipMaxTests);
        assertNotEq($.wrapper.maxDeposit(address(vault)), 0, "maxDeposit is 0 for vault");
    }

    function testMaxMintNonZeroForVaultAddress() public {
        vm.skip($.skipMaxTests);
        assertNotEq($.wrapper.maxMint(address(vault)), 0, "maxMint is 0 for vault");
    }

    function testMaxWithdrawNonZeroForVaultAddress() public {
        vm.skip($.skipMaxTests);
        // Give the Vault a share balance so maxWithdraw is meaningful.
        uint256 amount = $.minDeposit;
        vm.startPrank(user);
        $.underlyingToken.forceApprove(address($.wrapper), amount);
        $.wrapper.deposit(amount, address(vault));
        vm.stopPrank();

        assertNotEq($.wrapper.maxWithdraw(address(vault)), 0, "maxWithdraw is 0 for vault");
    }

    function testMaxRedeemNonZeroForVaultAddress() public {
        vm.skip($.skipMaxTests);
        // Give the Vault a share balance so maxRedeem is meaningful.
        uint256 amount = $.minDeposit;
        vm.startPrank(user);
        $.underlyingToken.forceApprove(address($.wrapper), amount);
        $.wrapper.deposit(amount, address(vault));
        vm.stopPrank();

        assertNotEq($.wrapper.maxRedeem(address(vault)), 0, "maxRedeem is 0 for vault");
    }

    function testDeposit__Fork__Fuzz(uint256 amountToDeposit) public {
        amountToDeposit = bound(amountToDeposit, $.minDeposit, userInitialUnderlying);

        uint256 convertedShares = $.wrapper.convertToShares(amountToDeposit);
        uint256 previewedShares = $.wrapper.previewDeposit(amountToDeposit);

        uint256 balanceUnderlyingBefore = $.underlyingToken.balanceOf(user);
        uint256 balanceSharesBefore = $.wrapper.balanceOf(user);

        vm.startPrank(user);
        $.underlyingToken.forceApprove(address($.wrapper), amountToDeposit);
        uint256 mintedShares = $.wrapper.deposit(amountToDeposit, user);
        vm.stopPrank();

        uint256 balanceUnderlyingAfter = $.underlyingToken.balanceOf(user);
        uint256 balanceSharesAfter = $.wrapper.balanceOf(user);

        assertEq(balanceUnderlyingAfter, balanceUnderlyingBefore - amountToDeposit, "Deposit is not EXACT_IN");
        assertEq(balanceSharesAfter, balanceSharesBefore + mintedShares, "Deposit minted shares do not match");
        assertApproxEqAbs(
            convertedShares,
            mintedShares,
            TOLERANCE,
            "Convert and actual operation difference is higher than tolerance"
        );
        assertApproxEqAbs(
            previewedShares,
            mintedShares,
            TOLERANCE,
            "Preview and actual operation difference is higher than tolerance"
        );

        // Mint _at least_ previewed shares.
        assertGe(mintedShares, previewedShares, "Minted shares is lower than converted minted");
    }

    function testMint__Fork__Fuzz(uint256 amountToMint) public {
        // When user mints, a round up may occur and add some wei in the amount of underlying required to deposit.
        // We leave some room (use up to 95%) to account for interest accrued after setup finishes.
        amountToMint = bound(
            amountToMint,
            $.minDeposit * $.underlyingToWrappedFactor,
            (userInitialShares * 95e16) / 1e18 - (TOLERANCE * $.underlyingToWrappedFactor)
        );

        uint256 convertedUnderlying = $.wrapper.convertToAssets(amountToMint);
        uint256 previewedUnderlying = $.wrapper.previewMint(amountToMint);

        uint256 balanceUnderlyingBefore = $.underlyingToken.balanceOf(user);
        uint256 balanceSharesBefore = $.wrapper.balanceOf(user);

        vm.startPrank(user);
        $.underlyingToken.forceApprove(address($.wrapper), previewedUnderlying);
        uint256 depositedUnderlying = $.wrapper.mint(amountToMint, user);
        vm.stopPrank();

        uint256 balanceUnderlyingAfter = $.underlyingToken.balanceOf(user);
        uint256 balanceSharesAfter = $.wrapper.balanceOf(user);

        assertEq(balanceUnderlyingAfter, balanceUnderlyingBefore - depositedUnderlying, "Mint assets do not match");
        assertEq(balanceSharesAfter, balanceSharesBefore + amountToMint, "Mint is not EXACT_OUT");
        assertApproxEqAbs(
            convertedUnderlying,
            depositedUnderlying,
            TOLERANCE,
            "Convert and actual operation difference is higher than tolerance"
        );
        assertApproxEqAbs(
            previewedUnderlying,
            depositedUnderlying,
            TOLERANCE,
            "Preview and actual operation difference is higher than tolerance"
        );

        // Deposit _at most_ `previewedUnderlying`.
        assertGe(previewedUnderlying, depositedUnderlying, "Previewed underlying is lower than converted deposited");
    }

    function testWithdraw__Fork__Fuzz(uint256 amountToWithdraw) public {
        // When user deposited to underlying, a round down may occur and remove some wei.
        amountToWithdraw = bound(amountToWithdraw, $.minDeposit, userInitialUnderlying - TOLERANCE);

        uint256 convertedShares = $.wrapper.convertToShares(amountToWithdraw);
        uint256 previewedShares = $.wrapper.previewWithdraw(amountToWithdraw);

        uint256 balanceUnderlyingBefore = $.underlyingToken.balanceOf(user);
        uint256 balanceSharesBefore = $.wrapper.balanceOf(user);

        vm.prank(user);
        uint256 burnedShares = $.wrapper.withdraw(amountToWithdraw, user, user);

        uint256 balanceUnderlyingAfter = $.underlyingToken.balanceOf(user);
        uint256 balanceSharesAfter = $.wrapper.balanceOf(user);

        assertEq(balanceUnderlyingAfter, balanceUnderlyingBefore + amountToWithdraw, "Withdraw is not EXACT_OUT");
        assertEq(balanceSharesAfter, balanceSharesBefore - burnedShares, "Withdraw burned shares do not match");
        assertApproxEqAbs(
            convertedShares,
            burnedShares,
            TOLERANCE,
            "Convert and actual operation difference is higher than tolerance"
        );
        assertApproxEqAbs(
            previewedShares,
            burnedShares,
            TOLERANCE,
            "Preview and actual operation difference is higher than tolerance"
        );

        // Burn _at most_ previewed shares.
        assertGe(previewedShares, burnedShares, "Previewed shares is lower than converted burned");
    }

    function testRedeem__Fork__Fuzz(uint256 amountToRedeem) public {
        amountToRedeem = bound(
            amountToRedeem,
            $.minDeposit * $.underlyingToWrappedFactor,
            userInitialShares - TOLERANCE
        );

        uint256 convertedAssets = $.wrapper.convertToAssets(amountToRedeem);
        uint256 previewedAssets = $.wrapper.previewRedeem(amountToRedeem);

        uint256 balanceUnderlyingBefore = $.underlyingToken.balanceOf(user);
        uint256 balanceSharesBefore = $.wrapper.balanceOf(user);

        vm.startPrank(user);
        uint256 withdrawnAssets = $.wrapper.redeem(amountToRedeem, user, user);
        vm.stopPrank();

        uint256 balanceUnderlyingAfter = $.underlyingToken.balanceOf(user);
        uint256 balanceSharesAfter = $.wrapper.balanceOf(user);

        assertEq(balanceUnderlyingAfter, balanceUnderlyingBefore + withdrawnAssets, "Redeem is not EXACT_IN");
        assertEq(balanceSharesAfter, balanceSharesBefore - amountToRedeem, "Redeem burned shares do not match");
        assertApproxEqAbs(
            convertedAssets,
            withdrawnAssets,
            TOLERANCE,
            "Convert and actual operation difference is higher than tolerance"
        );
        assertApproxEqAbs(
            previewedAssets,
            withdrawnAssets,
            TOLERANCE,
            "Preview and actual operation difference is higher than tolerance"
        );

        // Withdraw _at least_ `previewedAssets`.
        assertGe(withdrawnAssets, previewedAssets, "Previewed assets is lower than converted withdrawn");
    }

    function testAddLiquidityToBuffer__Fork__Fuzz(
        uint256 underlyingToInitialize,
        uint256 wrappedToInitialize,
        uint256 sharesToIssue
    ) public {
        underlyingToInitialize = bound(
            underlyingToInitialize,
            _bufferMinimumTotalSupply,
            $.underlyingToken.balanceOf(lp) / 10
        );
        wrappedToInitialize = bound(wrappedToInitialize, _bufferMinimumTotalSupply, $.wrapper.balanceOf(lp) / 10);
        sharesToIssue = bound(sharesToIssue, _bufferMinimumTotalSupply, $.underlyingToken.balanceOf(lp) / 2);

        vm.prank(lp);
        bufferRouter.initializeBuffer($.wrapper, underlyingToInitialize, wrappedToInitialize, 0);
        uint256 totalShares = vault.getBufferTotalShares($.wrapper);

        vm.prank(lp);
        (uint256 underlyingDeposited, uint256 wrappedDeposited) = bufferRouter.addLiquidityToBuffer(
            $.wrapper,
            _MAX_UINT128,
            _MAX_UINT128,
            sharesToIssue
        );

        assertGe(
            underlyingDeposited,
            (sharesToIssue * underlyingToInitialize) / totalShares,
            "User spent less underlying tokens than it should"
        );
        assertGe(
            wrappedDeposited,
            (sharesToIssue * wrappedToInitialize) / totalShares,
            "User spent less wrapped tokens than it should"
        );
    }

    function testRemoveLiquidityFromBuffer__Fork__Fuzz(
        uint256 underlyingToInitialize,
        uint256 wrappedToInitialize,
        uint256 sharesToRemove
    ) public {
        underlyingToInitialize = bound(
            underlyingToInitialize,
            _bufferMinimumTotalSupply,
            $.underlyingToken.balanceOf(lp) / 10
        );
        wrappedToInitialize = bound(wrappedToInitialize, _bufferMinimumTotalSupply, $.wrapper.balanceOf(lp) / 10);

        vm.prank(lp);
        uint256 lpShares = bufferRouter.initializeBuffer($.wrapper, underlyingToInitialize, wrappedToInitialize, 0);
        uint256 totalShares = vault.getBufferTotalShares($.wrapper);

        sharesToRemove = bound(sharesToRemove, 0, lpShares);

        vm.prank(lp);
        (uint256 underlyingRemoved, uint256 wrappedRemoved) = vault.removeLiquidityFromBuffer(
            $.wrapper,
            sharesToRemove,
            0,
            0
        );

        assertLe(
            underlyingRemoved,
            (sharesToRemove * underlyingToInitialize) / totalShares,
            "User received more underlying tokens than it should"
        );
        assertLe(
            wrappedRemoved,
            (sharesToRemove * wrappedToInitialize) / totalShares,
            "User received more wrapped tokens than it should"
        );
    }

    function testAddAndRemoveLiquidityFromBuffer__Fork__Fuzz(
        uint256 underlyingToInitialize,
        uint256 wrappedToInitialize,
        uint256 sharesToIssueAndRemove
    ) public {
        uint256 initToAddFactor = $.initToAddFactor;
        underlyingToInitialize = bound(
            underlyingToInitialize,
            _bufferMinimumTotalSupply,
            $.underlyingToken.balanceOf(lp) / initToAddFactor
        );
        wrappedToInitialize = bound(
            wrappedToInitialize,
            _bufferMinimumTotalSupply,
            $.wrapper.balanceOf(lp) / initToAddFactor
        );

        vm.prank(lp);
        uint256 initShares = bufferRouter.initializeBuffer($.wrapper, underlyingToInitialize, wrappedToInitialize, 0);

        sharesToIssueAndRemove = bound(sharesToIssueAndRemove, 0, initShares * initToAddFactor);

        vm.prank(alice);
        (uint256 underlyingDeposited, uint256 wrappedDeposited) = bufferRouter.addLiquidityToBuffer(
            $.wrapper,
            _MAX_UINT128,
            _MAX_UINT128,
            sharesToIssueAndRemove
        );

        vm.prank(alice);
        (uint256 underlyingRemoved, uint256 wrappedRemoved) = vault.removeLiquidityFromBuffer(
            $.wrapper,
            sharesToIssueAndRemove,
            0,
            0
        );

        assertLe(underlyingRemoved, underlyingDeposited, "User received more than they added");
        assertLe(wrappedRemoved, wrappedDeposited, "User received more than they added");
    }

    function testPreviewDepositRounding__Fork__Fuzz(uint256 amount) public view {
        amount = bound(amount, 1, 100_000_000e18);
        uint256 previewRoundDown = $.wrapper.previewDeposit(amount - 1);
        vm.assume(previewRoundDown > 0);
        previewRoundDown -= 1;
        uint256 preview = $.wrapper.previewDeposit(amount);
        assertLe(previewRoundDown, preview, "Preview round down does not match expectations");
    }

    function testPreviewMintRounding__Fork__Fuzz(uint256 amount) public view {
        amount = bound(amount, 0, 100_000_000e18);
        uint256 previewRoundUp = $.wrapper.previewMint(amount + 1) + 1;
        uint256 preview = $.wrapper.previewMint(amount);
        assertGe(previewRoundUp, preview, "Preview round up does not match expectations");
    }

    function testPreviewRedeemRounding__Fork__Fuzz(uint256 amount) public view {
        amount = bound(amount, 1, 100_000_000e18);
        uint256 previewRoundDown = $.wrapper.previewRedeem(amount - 1);
        vm.assume(previewRoundDown > 0);
        previewRoundDown -= 1;
        uint256 preview = $.wrapper.previewRedeem(amount);
        assertLe(previewRoundDown, preview, "Preview round down does not match expectations");
    }

    function testPreviewWithdrawRounding__Fork__Fuzz(uint256 amount) public view {
        amount = bound(amount, 0, 100_000_000e18);
        uint256 previewRoundUp = $.wrapper.previewWithdraw(amount + 1) + 1;
        uint256 preview = $.wrapper.previewWithdraw(amount);
        assertGe(previewRoundUp, preview, "Preview round up does not match expectations");
    }

    function _initializeWallet(address receiver) private {
        uint256 initialDeposit = $.amountToDonate / 2;

        vm.prank($.underlyingDonor);
        $.underlyingToken.safeTransfer(receiver, $.amountToDonate);

        vm.startPrank(receiver);
        $.underlyingToken.forceApprove(address($.wrapper), initialDeposit);
        try $.wrapper.deposit(initialDeposit, receiver) {} catch {
            revert(
                "Wrapper deposit failed during wallet initialization. "
                "This wrapper may use a 2-step deposit mechanism that is incompatible with these tests and the buffer infrastructure."
            );
        }
        vm.stopPrank();
    }

    function _setupAllowance(address sender) private {
        vm.startPrank(sender);
        $.underlyingToken.forceApprove(address(permit2), type(uint256).max);
        $.wrapper.approve(address(permit2), type(uint256).max);

        permit2.approve(address($.underlyingToken), address(bufferRouter), type(uint160).max, type(uint48).max);
        permit2.approve(address($.wrapper), address(bufferRouter), type(uint160).max, type(uint48).max);
        vm.stopPrank();
    }

    function _selectFork(ForkState memory forkState) private {
        permit2 = _PERMIT2;
        bufferRouter = _BUFFER_ROUTER;
        vault = _VAULT;

        uint256 expectedChainId;
        uint256 defaultBlock;
        string memory overrideVar;
        string memory drpcSlug;

        // Default blocks are right after Frontier's Vault + BufferRouter deployment on each chain.
        if (_compareStrings(forkState.network, "mainnet")) {
            expectedChainId = 1;
            defaultBlock = 26444061;
            overrideVar = "MAINNET_RPC_URL";
            drpcSlug = "ethereum";
        } else if (_compareStrings(forkState.network, "base")) {
            expectedChainId = 8453;
            defaultBlock = 56624231;
            overrideVar = "BASE_RPC_URL";
            drpcSlug = "base";
        } else if (_compareStrings(forkState.network, "monad")) {
            expectedChainId = 143;
            defaultBlock = 124805580;
            overrideVar = "MONAD_RPC_URL";
            drpcSlug = "monad";
        } else if (_compareStrings(forkState.network, "sepolia")) {
            expectedChainId = 11155111;
            defaultBlock = 11963278;
            overrideVar = "SEPOLIA_RPC_URL";
            drpcSlug = "sepolia";
        } else {
            revert(string.concat("Network not registered in ERC4626WrapperBaseTest: ", forkState.network));
        }

        if (forkState.blockNumber == 0) {
            forkState.blockNumber = defaultBlock;
        }

        // If Forge already has an active fork (e.g. via `--rpc-url` / `--fork-url`), verify the chain and
        // roll it to the test's pinned block so callers don't also need RPC env vars set.
        try vm.activeFork() returns (uint256) {
            require(
                block.chainid == expectedChainId,
                string.concat("Active fork chainId does not match forkState.network (", forkState.network, ")")
            );
            vm.rollFork(forkState.blockNumber);
            return;
        } catch {}

        string memory rpcUrl = vm.envOr(overrideVar, string(""));
        if (bytes(rpcUrl).length == 0) {
            string memory drpcKey = vm.envOr("DRPC_API_KEY", string(""));
            require(
                bytes(drpcKey).length > 0,
                string.concat("Missing RPC config: pass --rpc-url or set DRPC_API_KEY / ", overrideVar, " in .env")
            );
            rpcUrl = string.concat("https://lb.drpc.live/", drpcSlug, "/", drpcKey);
        }

        vm.createSelectFork({ blockNumber: forkState.blockNumber, urlOrAlias: rpcUrl });
    }

    function _compareStrings(string memory a, string memory b) private pure returns (bool) {
        return (keccak256(abi.encodePacked((a))) == keccak256(abi.encodePacked((b))));
    }
}
