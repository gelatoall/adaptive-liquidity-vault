// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import "@openzeppelin/contracts/utils/math/Math.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {IRedemptionVault, IRedemptionManager, VenueWithdrawalParams} from "../interfaces/ICoreInterfaces.sol";

/// @title RedemptionManager
/// @notice Manages FIFO redemption requests and escrowed vault shares.
/// @dev Processes venue withdrawals and settlement atomically.
contract RedemptionManager is IRedemptionManager, ReentrancyGuard {
    using SafeERC20 for IERC20;

    /// @notice Maximum lifetime of an asynchronous redemption request.
    uint256 public constant MAX_REDEEM_REQUEST_DURATION = 7 days;

    /// @notice Vault whose asynchronous redemptions are managed by this contract.
    IRedemptionVault public immutable vault;

    /// @notice ERC20 vault-share token escrowed by queued requests.
    IERC20 public immutable sharesToken;

    /// @notice Vault token0 used to snapshot request-specific idle balances.
    IERC20 public immutable token0;

    /// @notice Vault token1 used to snapshot request-specific idle balances.
    IERC20 public immutable token1;

    /// @notice Proportional liquidity allocated to one venue.
    struct VenueAllocation {
        uint256 venueId;
        uint256 liquidity;
    }

    /// @notice A redemption request and its links in the FIFO queue.
    struct RedeemRequest {
        address owner;
        address receiver;
        uint256 shares;
        uint256 deadline;
        uint256 previousRequestId;
        uint256 nextRequestId;
        RedeemRequestStatus status;
    }

    /// @notice Lifecycle state of an asynchronous redemption request.
    enum RedeemRequestStatus {
        NONE,
        PENDING,
        PROCESSING,
        PROCESSED,
        CANCELLED,
        EXPIRED,
        REFUNDED
    }

    /// @notice Id assigned to the next redemption request.
    uint256 public nextRedeemRequestId = 1;

    /// @notice Oldest queued asynchronous redemption request.
    uint256 public redeemQueueHead;

    /// @notice Newest queued asynchronous redemption request.
    uint256 public redeemQueueTail;

    /// @notice Total shares escrowed by queued `PENDING` and `PROCESSING` redemption requests.
    uint256 public totalPendingRedeemShares;

    /// @notice Redemption request data indexed by request id.
    mapping(uint256 => RedeemRequest) public redeemRequests;

    /// @notice Emitted when shares are escrowed in a new asynchronous redemption request.
    event RedeemRequested(
        uint256 indexed requestId,
        address indexed owner,
        address indexed receiver,
        uint256 shares,
        uint256 deadline
    );

    /// @notice Emitted when the receiver is paid and the escrowed shares are burned.
    event RedeemRequestProcessed(uint256 indexed requestId, uint256 amount0Out, uint256 amount1Out);

    /// @notice Emitted when a request owner cancels a pending request.
    event RedeemRequestCancelled(uint256 indexed requestId, address indexed owner);

    /// @notice Emitted when an expired request is removed and its escrowed shares are returned.
    event RedeemRequestExpired(uint256 indexed requestId, address indexed owner);

    /// @notice Emitted when a pending request becomes too small to withdraw liquidity from a nonempty venue.
    event RedeemRequestRefunded(uint256 indexed requestId, address indexed owner, uint256 shares);

    /// @notice Thrown when a caller is neither the current vault owner nor keeper.
    error NotOwnerOrKeeper();
    /// @notice Thrown when an address argument is zero.
    error ZeroAddress();
    /// @notice Thrown when a request attempts to escrow zero shares.
    error ZeroShares();
    /// @notice Thrown when the caller does not own enough vault shares.
    error InsufficientShares();

    /// @notice Thrown when a request deadline is not in the permitted future window.
    error InvalidRedeemRequestDeadline();
    /// @notice Thrown when processing a request past its deadline.
    error RedeemRequestDeadlineExpired();
    /// @notice Processing and cancellation require a pending request.
    error RedeemRequestNotPending();
    /// @notice Thrown when a caller attempts to cancel another account's request.
    error NotRedeemRequestOwner();
    /// @notice Thrown when the request deadline has not yet passed.
    error RedeemRequestNotExpired();
    /// @notice Thrown when processing an empty queue.
    error NoPendingRedeemRequest();
    /// @notice Thrown when an asynchronous request is unnecessary because idle liquidity can cover it immediately.
    error IdleLiquidityAvailable();

    /// @notice Thrown when a request's proportional venue liquidity rounds down to zero.
    error RedeemLiquidityTooSmall();

    /// @notice A venue is missing its withdrawal parameters.
    error MissingWithdrawalParams(uint256 venueId);

    modifier onlyVaultOwnerOrKeeper() {
        if (msg.sender != vault.owner() && msg.sender != vault.keeper()) {
            revert NotOwnerOrKeeper();
        }
        _;
    }

    /// @dev Blocks new requests and settlement while the vault is paused.
    modifier whenVaultNotPaused() {
        if (vault.paused()) revert Pausable.EnforcedPause();
        _;
    }

    constructor(address _vault) {
        if (_vault == address(0)) revert ZeroAddress();

        vault = IRedemptionVault(_vault);
        sharesToken = IERC20(_vault);
        token0 = IERC20(vault.token0());
        token1 = IERC20(vault.token1());
    }

    /// @inheritdoc IRedemptionManager
    function isProcessing() external view override returns (bool) {
        return redeemRequests[redeemQueueHead].status == RedeemRequestStatus.PROCESSING;
    }

    /// @notice Escrows shares when idle liquidity cannot cover a redemption.
    /// @dev Rejects requests that round down to zero in any nonempty venue.
    function requestRedeem(
        uint256 shares,
        address receiver,
        uint256 deadline
    ) external whenVaultNotPaused nonReentrant returns (uint256 requestId) {
        address requestOwner = msg.sender;

        if (shares == 0) revert ZeroShares();
        if (receiver == address(0)) revert ZeroAddress();
        if (shares > sharesToken.balanceOf(requestOwner)) revert InsufficientShares();

        if (deadline <= block.timestamp || deadline > block.timestamp + MAX_REDEEM_REQUEST_DURATION) {
            revert InvalidRedeemRequestDeadline();
        }

        vault.accrueManagementFee();

        if (!vault.requiresQueuedRedeem(shares)) revert IdleLiquidityAvailable();

        (bool valid,) = _previewVenueAllocations(shares, sharesToken.totalSupply());
        if (!valid) revert RedeemLiquidityTooSmall();

        requestId = nextRedeemRequestId++;
        redeemRequests[requestId] = RedeemRequest({
            owner: requestOwner,
            receiver: receiver,
            shares: shares,
            deadline: deadline,
            previousRequestId: 0,
            nextRequestId: 0,
            status: RedeemRequestStatus.PENDING
        });
        _appendRedeemRequestToQueue(requestId);

        totalPendingRedeemShares += shares;

        sharesToken.safeTransferFrom(requestOwner, address(this), shares);

        emit RedeemRequested(requestId, requestOwner, receiver, shares, deadline);
    }

    /// @notice Atomically withdraws liquidity and settles the FIFO queue head.
    /// @dev Only the vault owner or keeper may process requests.
    ///      If a nonempty venue allocation rounds to zero, the owner gets the shares back.
    /// @param withdrawalParams Adapter parameters for each nonempty venue.
    /// @return amount0Out Token0 paid to the receiver, or zero on refund.
    /// @return amount1Out Token1 paid to the receiver, or zero on refund.
    function processNextRedeemRequest(
        VenueWithdrawalParams[] calldata withdrawalParams
    )
        external
        onlyVaultOwnerOrKeeper
        whenVaultNotPaused
        nonReentrant
        returns (uint256 amount0Out, uint256 amount1Out)
    {
        uint256 requestId = redeemQueueHead;
        if (requestId == 0) revert NoPendingRedeemRequest();

        RedeemRequest storage request = redeemRequests[requestId];
        if (request.status != RedeemRequestStatus.PENDING) revert RedeemRequestNotPending();
        if (block.timestamp > request.deadline) revert RedeemRequestDeadlineExpired();

        vault.accrueManagementFee();

        uint256 shares = request.shares;
        uint256 supply = sharesToken.totalSupply();

        (bool valid, VenueAllocation[] memory allocations) = _previewVenueAllocations(shares, supply);

        if (!valid) {
            request.status = RedeemRequestStatus.REFUNDED;
            _returnEscrowedShares(requestId, request);

            emit RedeemRequestRefunded(requestId, request.owner, shares);
            return (0, 0);
        }

        // Snapshot idle balances before withdrawing liquidity.
        amount0Out = Math.mulDiv(token0.balanceOf(address(vault)), shares, supply);
        amount1Out = Math.mulDiv(token1.balanceOf(address(vault)), shares, supply);

        request.status = RedeemRequestStatus.PROCESSING;

        // Withdraw each venue's proportional liquidity.
        for (uint256 i = 0; i < allocations.length; i++) {
            VenueAllocation memory allocation = allocations[i];
            uint256 venueId = allocation.venueId;
            uint256 liquidity = allocation.liquidity;
            if (liquidity == 0) continue;

            bytes calldata params = _getVenueWithdrawalParams(venueId, withdrawalParams);

            (uint256 amount0, uint256 amount1) = vault.fundQueuedRedeemFromVenue(venueId, liquidity, shares, supply, params);

            amount0Out += amount0;
            amount1Out += amount1;
        }

        // Burn escrowed shares and pay the receiver.
        vault.settleQueuedRedeem(shares, supply, request.receiver, request.owner, amount0Out, amount1Out);

        request.status = RedeemRequestStatus.PROCESSED;

        totalPendingRedeemShares -= shares;
        _removeRedeemRequestFromQueue(requestId);

        emit RedeemRequestProcessed(requestId, amount0Out, amount1Out);
    }

    /// @notice Cancels a pending request and returns its escrowed shares to its owner.
    /// @param requestId Pending request to cancel.
    function cancelRedeemRequest(uint256 requestId) external nonReentrant {
        RedeemRequest storage request = redeemRequests[requestId];
        if (request.status != RedeemRequestStatus.PENDING) {
            revert RedeemRequestNotPending();
        }

        if (msg.sender != request.owner) {
            revert NotRedeemRequestOwner();
        }

        request.status = RedeemRequestStatus.CANCELLED;
        _returnEscrowedShares(requestId, request);

        emit RedeemRequestCancelled(requestId, request.owner);
    }

    /// @notice Returns escrowed shares after a pending request expires.
    /// @dev Anyone may expire a request after its deadline.
    function expireRedeemRequest(uint256 requestId) external nonReentrant {
        RedeemRequest storage request = redeemRequests[requestId];
        if (request.status != RedeemRequestStatus.PENDING) {
            revert RedeemRequestNotPending();
        }

        if (block.timestamp <= request.deadline) {
            revert RedeemRequestNotExpired();
        }

        request.status = RedeemRequestStatus.EXPIRED;
        _returnEscrowedShares(requestId, request);

        emit RedeemRequestExpired(requestId, request.owner);
    }

    /// @notice Appends a newly created request to the tail of the redemption queue.
    function _appendRedeemRequestToQueue(uint256 requestId) internal {
        RedeemRequest storage request = redeemRequests[requestId];

        if (redeemQueueTail == 0) {
            redeemQueueHead = requestId;
        } else {
            redeemRequests[redeemQueueTail].nextRequestId = requestId;
            request.previousRequestId = redeemQueueTail;
        }

        redeemQueueTail = requestId;
    }

    /// @notice Unlinks a queued request while preserving its terminal request record.
    function _removeRedeemRequestFromQueue(uint256 requestId) internal {
        RedeemRequest storage request = redeemRequests[requestId];
        uint256 previousRequestId = request.previousRequestId;
        uint256 nextRequestId = request.nextRequestId;

        if (previousRequestId == 0) { // remove first request
            // The next request becomes the new head.
            redeemQueueHead = nextRequestId;
        } else { // remove middle request
            redeemRequests[previousRequestId].nextRequestId = nextRequestId;
        }

        if (nextRequestId == 0) { // remove last request
            // The previous request becomes the new tail.
            redeemQueueTail = previousRequestId;
        } else { // remove middle request
            redeemRequests[nextRequestId].previousRequestId = previousRequestId;
        }

        request.previousRequestId = 0;
        request.nextRequestId = 0;
    }

    /// @notice Unlinks the request and returns shares to its owner.
    function _returnEscrowedShares(uint256 requestId, RedeemRequest storage request) internal {
        totalPendingRedeemShares -= request.shares;
        _removeRedeemRequestFromQueue(requestId);
        sharesToken.safeTransfer(request.owner, request.shares);
    }

    /// @notice Computes proportional withdrawals for nonempty venues.
    /// @return valid True if each nonempty venue contributes at least one liquidity unit.
    /// @return allocations Per-venue amounts. Ignore this array if valid is false.
    function _previewVenueAllocations(uint256 shares, uint256 supply)
        internal
        view
        returns (bool valid, VenueAllocation[] memory allocations)
    {
        uint256 count = vault.venueCount();
        allocations = new VenueAllocation[](count);

        for (uint256 i = 0; i < count; i++) {
            uint256 venueId = vault.venueIds(i);
            uint256 liquidity = vault.venueLiquidity(venueId);

            if (liquidity == 0) continue;

            uint256 liquidityToWithdraw = Math.mulDiv(liquidity, shares, supply);

            if (liquidityToWithdraw == 0) return (false, allocations);

            allocations[i] = VenueAllocation({
                venueId: venueId,
                liquidity: liquidityToWithdraw
            });
        }

        return (true, allocations);
    }

    /// @dev Returns withdrawal parameters for the requested venue.
    function _getVenueWithdrawalParams(
        uint256 venueId,
        VenueWithdrawalParams[] calldata withdrawalParams
    ) internal pure returns (bytes calldata) {
        for (uint256 i = 0; i < withdrawalParams.length; i++) {
            if (withdrawalParams[i].venueId == venueId) {
                return withdrawalParams[i].params;
            }
        }

        revert MissingWithdrawalParams(venueId);
    }
}
