#!/usr/bin/env python3
"""Run only the selected first-level project module; never fall back to a full suite."""
import argparse
import os
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parent.parent
# SwiftPM currently keeps business modules in two shared, flat test targets.
# Keep exact discovered identifiers here, not broad substrings or whole targets.
SWIFT = {
    "optimize-flow": (
        "DesktopPresentationTests.OptimizeFlowTests/openingOptimizeTabNeverRequestsAnInspection()",
        "DesktopPresentationTests.OptimizeFlowTests/maintenanceNeedsACompletedInspectionWithReadyItems()",
        "DesktopPresentationTests.OptimizeFlowTests/optimizeRunsRealStepsAndReturnsFromTheGroupedReport()",
        "DesktopPresentationTests.OptimizeFlowTests/optimizeReadOnlyInspectionCannotCountCandidatesAsMaintained()",
        "DesktopPresentationTests.OptimizeFlowTests/stoppedOptimizationCannotReplaceANewerInspectionOrLoseAFinishedAction()",
        "DesktopPresentationTests.OptimizeFlowTests/maintenancePlanAndExclusionsNeverWidenRefreshCommands()",
        "DesktopPresentationTests.DesktopPresentationTests/navigationAndReferenceCoverageAreDistinctFromBusinessProgress()",
    ),
    "optimize-scan-live": ("DesktopPresentationTests.OptimizeFlowTests/liveOptimizationInspectsLocalMachineWithoutApplyingActions()",),
    "software-update-replica": (
        "DesktopPresentationTests.SoftwareUpdateReplicaTests/automaticScanChecksReceiptBackedAppsOnlyAndReusesTheWindowCache()",
        "DesktopPresentationTests.SoftwareUpdateReplicaTests/installedListUsesRealSizeDatesAndStableFilters()",
        "DesktopPresentationTests.SoftwareUpdateReplicaTests/batchUpdateHandoffsDeduplicateTheStoreAndRejectAReplacedApp()",
        "DesktopPresentationTests.SoftwareUpdateReplicaTests/toolUpdatesChooseTheOwningManagerAndExactTarget()",
        "DesktopPresentationTests.SoftwareUpdateReplicaTests/latestVendorBuildsRequireExactIdentityVersionAndTrustedDestination()",
    ),
    "software-updates-live": ("DesktopPresentationTests.SoftwareUpdateReplicaTests/realReferenceAppsPopulateUpdateGroupsAndRenderWithoutInstalling()",),
    "app-store-updates": (
        "DesktopPresentationTests.installedRowChecksOneBundleAndRestoresWithoutLookingUpAgain()",
        "DesktopPresentationTests.AppStoreUpdatePageIgnoreFlowTests/selectingAnotherAppRetainsOnlyMatchingVersionEvidence()",
        "DesktopPresentationTests.AppStoreUpdatePageIgnoreFlowTests/positiveIgnorePersistsAndRemainsSuppressedOnExplicitRecheck()",
        "DesktopPresentationTests.AppStoreUpdatePageIgnoreFlowTests/malformedResponsesNeverMatchIgnoreRule()",
        "DesktopPresentationTests.AppStoreUpdatePageIgnoreFlowTests/otherVersionAndBundleAreNotSuppressed()",
        "DesktopPresentationTests.AppStoreUpdatePageIgnoreFlowTests/restoreThenExplicitRecheckBringsReminderBack()",
        "DesktopPresentationTests.AppStoreUpdateHiddenListTests/rowRestoreRemovesExactRuleKeepsOthersWithoutAutoRefresh()",
        "DesktopPresentationTests.AppStoreUpdateHiddenListTests/corruptPayloadRefusesRowRestoreAndKeepsBytes()",
        "DesktopPresentationTests.AppStoreUpdateHiddenListTests/previewMountsWithoutListAndWritesNoPreferences()",
    ),
    "network-speed-live": ("DesktopPresentationTests.systemSpeedPublishesBeforeCompletionAndRendersMeasuredValues()",),
    "bounded-read-command": (
        "ResourceCoreTests.readCommandDoesNotInheritUnrelatedDescriptors()",
        "ResourceCoreTests.readCommandKeepsChildTemporaryFilesSeparateFromCapturedOutput()",
        "ResourceCoreTests.readCommandStopsItsGroupWhenTheLeaderExits()",
        "ResourceCoreTests.cancellationStopsLongRunningProcess()",
    ),
    "network-measurements": (
        "ResourceCoreTests.NetworkMeasurementsTests/speedProgressDecodesOnlyCompleteMeasuredFields()",
        "ResourceCoreTests.NetworkMeasurementsTests/cancellingLiveSpeedOutputStopsItsChild()",
        "DesktopPresentationTests.speedShowsOnlyCurrentRunSamplesThenFreezesTheFinalReport()",
        "DesktopPresentationTests.speedRetryCannotReplaceLastSuccessWithACancelledRun()",
        "DesktopPresentationTests.networkAndUpdateScreensRenderAtWindowSize()",
        "ResourceCoreTests.NetworkMeasurementsTests/nettopUsesPairedCountersAndRejectsRestarts()",
        "ResourceCoreTests.NetworkMeasurementsTests/speedParserKeepsMissingMetricsSeparate()",
    ),
    "clean-orbit": (
        "ResourceCoreTests.aiDataInventoryReadsOnlyMetadataAndDoesNotFollowLinks()",
        "ResourceCoreTests.macAndAIPresetsStaySeparateAndHonorProtectedPaths()",
        "ResourceCoreTests.expandedOrbitCacheRulesMeasureOnlyTheNamedCacheLeaves()",
        "DesktopPresentationTests.localScanProgressAndReviewScreensUseMeasuredFixtureData()",
        "DesktopPresentationTests.ordinaryScanSharesOnlyCacheRulesAndValidatesPathActions()",
        "DesktopPresentationTests.stoppedLocalScanCannotReplaceTheResultOfTheNextScan()",
        "DesktopPresentationTests.twoCleanPlanetsFollowDistinctArcsIntoAndOutOfTheSameCenter()",
    ),
    "optimize-command": ("ResourceCoreTests.appCommandAuditRejectsBrokenHelpersValidAppsAndUnrelatedLinks()",),
    "planet-motion": (
        "DesktopPresentationTests.nativePlanetTexturePreservesFineMeridiansInsteadOfUpscalingABlurredImage()",
        "DesktopPresentationTests.cleanHomeShowsTheTwoPlanetSizesInANativeRetinaWindow()",
        "DesktopPresentationTests.planetTexturesRotateContinuouslyAtDisplayRefresh()",
        "DesktopPresentationTests.retinaPlanetFramesRetainEnoughDetailForTheHomepage()",
    ),
    "app-local-metadata": (
        "ResourceCoreTests.appLocalMetadataReadsVersionAndDatesFromFixtureBundle()",
        "ResourceCoreTests.appLocalMetadataRelativeAndDateLabels()",
        "ResourceCoreTests.softwareInventoryCacheRoundTripsAppsAndMetadata()",
        "ResourceCoreTests.softwareInventoryCacheRejectsMissingOrCorruptFile()",
    ),
    "software-inventory": (
        "DesktopPresentationTests.AppsDashboardPageF184Tests/uninstallStatusRendersMarsOffscreenOnlyWhileWaitingForAList()",
        "DesktopPresentationTests.AppsDashboardPageF184Tests/retainedOldListAfterFailureStaysLoaded()",
        "DesktopPresentationTests.AppsDashboardPageF184Tests/countOnlyShownWithCredibleList()",
        "DesktopPresentationTests.AppsDashboardPageF019Tests/previewSizeFilterMarksFiltersActive()",
        "ResourceCoreTests.UninstallDiscoveryRootsF183Tests/applicationsChannelInjectsExistingPerUserRoots()",
        "ResourceCoreTests.UninstallDiscoveryRootsF183Tests/missingRootsAreNotInjected()",
        "ResourceCoreTests.UninstallDiscoveryRootsF183Tests/onlyApplicationsRequestCarriesDiscoveryRoots()",
        "ResourceCoreTests.UninstallDiscoveryRootsF183Tests/applicationListCachePersistsWhileWorkerHomesStayPrivate()",
        "ResourceCoreTests.AppInventoryVisibilityTests/aliasesAndNestedHelpersAreExcludedFromTrustedApps()",
        "ResourceCoreTests.AppInventoryVisibilityTests/exactHelperBundleIDIsExcludedWithoutPrefixWildcard()",
        "ResourceCoreTests.AppInventoryVisibilityTests/liveInventoryVisibilityKeepsOnlyDirectoriesWhenRequested()",
        "ResourceCoreTests.AppSizeBackfillTests/formattedSizeMatchesCLIUnits()",
        "ResourceCoreTests.AppSizeBackfillTests/unknownSizeDetectionKeepsKnownAndSteamManagedRows()",
        "ResourceCoreTests.AppSizeBackfillTests/measuresOnlyUnknownMainBundlesAndSkipsLinksAndContainers()",
        "ResourceCoreTests.NativeAppInventoryTests/scanDiscoversMainAppsAndLocalizedNamesWithoutNestedOrAliasEntries()",
        "ResourceCoreTests.NativeAppInventoryTests/cacheValidationDetectsLanguageMetadataVersionAndRootChanges()",
        "ResourceCoreTests.NativeAppInventoryTests/lprojCandidatesFollowLocaleSpellingOrder()",
    ),
    "disk-presentation": (
        "DesktopPresentationTests.DiskDistributionPageTests/pageRendersOffscreenWithoutActivatingOrHostRead()",
        "DesktopPresentationTests.DiskDistributionPageTests/overviewAndScanStatesRenderWithoutHostActions()",
        "DesktopPresentationTests.DiskTreemapPageTests/overviewAllowsListedNestedDirectoryAndRejectsUnlistedOrLinkedEntries()",
    ),
    "status-presentation": (
        "DesktopPresentationTests.StatusDashboardProcessRankingTests/statusRouteShowsTheRankingAndPreservesMissingMetrics()",
        "DesktopPresentationTests.StatusDashboardProcessRankingTests/compactProcessTableSortsAllRowsAndKeepsUnknownLast()",
        "DesktopPresentationTests.StatusDashboardProcessRankingTests/nativeSearchEditsTheNarrowStatusPageWithoutRefreshing()",
        "DesktopPresentationTests.StatusDashboardProcessRankingTests/processListKeepsOnlyApplicationRowsWhenAppFilterHidesSystemProcesses()",
        "DesktopPresentationTests.StatusDashboardProcessRankingTests/processListDistinguishesNoApplicationRowsFromUnavailableRanking()",
        "DesktopPresentationTests.StatusDashboardProcessRankingTests/processAppIconStoreEvictsDepartedPIDs()",
        "DesktopPresentationTests.StatusTrendTests/trendStoreRecordsFiniteInRangeSamplesAndBoundsHistory()",
        "DesktopPresentationTests.StatusTrendTests/chartGeometryNormalizesBoundedFlatAndInvalidSeries()",
        "DesktopPresentationTests.StatusTrendTests/previewTrendsAreDeterministicAroundFixtureValues()",
        "DesktopPresentationTests.StatusCardInfoTests/eachCardBadgeComesFromTheSnapshotAndDetailsStayReadOnly()",
        "DesktopPresentationTests.StatusCardInfoTests/missingTelemetryNeverBecomesZeroOrAFabricatedValue()",
        "DesktopPresentationTests.StatusCardInfoTests/fanBadgeUsesOnlyMeasuredPositiveRpmAgainstMaximum()",
        "DesktopPresentationTests.StatusCardInfoTests/networkInterfaceClassificationKeepsUnknownNamesAsEvidence()",
        "ResourceCoreTests.hardwareEvidenceDecodesTrimmedHardwareAndUptimeFields()",
        "ResourceCoreTests.hardwareEvidenceKeepsGoodFieldsWhenSiblingsAreInvalid()",
        "ResourceCoreTests.thermalTemperaturesRequirePositiveValidCelsius()",
        "ResourceCoreTests.f051FullProcessesPreferTheCompleteListAndFallBackToTopProcesses()",
        "ResourceCoreTests.f051EmptyListIsNotAnUnavailableList()",
        "ResourceCoreTests.ProcessOriginF052Tests/linksParentsFromTheSameRankingEvenWhenTheFilterHidesThem()",
        "ResourceCoreTests.ProcessOriginF052Tests/showsRecordedPIDWithoutAttributingAnOutOfListParent()",
        "ResourceCoreTests.ProcessOriginF052Tests/rejectsAmbiguousPIDMatchesAnywhereInTheList()",
    ),
    "ai-session-review": (
        "ResourceCoreTests.scansFixedRootsOnlyJSONLWithToolAttributionAndMetadata()",
        "ResourceCoreTests.retentionFiltersAtBoundaryAndHandlesNonPositiveDays()",
        "ResourceCoreTests.retentionReportExcludesMissingModifiedTimeAndSaturatesBytes()",
        "ResourceCoreTests.symlinksAndSpecialFilesAreSkippedWithoutReadingExternals()",
        "ResourceCoreTests.unreadableDirectoryIsReportedWhileGoodSessionsRemain()",
        "ResourceCoreTests.entryTimeAndCancellationLimitsAreReported()",
        "ResourceCoreTests.emptyRootIsCompleteButMissingFixedRootsStayReadable()",
        "ResourceCoreTests.missingProjectsSeparatesCheckedUnknownMissingAndNeverLeaksContent()",
        "DesktopPresentationTests.AIReviewIntegrationTests/previewPageRendersAllSectionsOffscreen()",
    ),
    "ai-hooks": tuple("ResourceCoreTests.AIHookMCPAuditTests/" + name + "()" for name in [
        "hooksAndMCPServersReportOnlyMissingPaths",
        "tildeExpandsAgainstProvidedRootInsteadOfHostHome",
        "bareCommandsArgumentsAndQuotedPathsAreHandledConservatively",
        "corruptSymlinkOversizeAndNonRegularConfigsAreNotFollowedOrModified",
        "reportOmitsArgumentsEnvironmentValuesAndSecrets",
        "nestedProjectsCursorHooksAndStableOrderingAreDeterministic",
        "directHookArraysAndUnnamedHooksUseFallbackEntry",
    ]),
    "ai-versions-ollama": (
        "ResourceCoreTests.aiVersionsVerifiedActiveMarksOldCandidatesAndMeasuresSizes()",
        "ResourceCoreTests.aiVersionsUnresolvedActiveStatesNeverMarkOldCandidates()",
        "ResourceCoreTests.aiVersionsMissingOrSymlinkedRootsAreOmittedAndNeverFollowed()",
        "ResourceCoreTests.aiVersionsSkipsSymlinkEntriesAndMarksNestedLinksIncomplete()",
        "ResourceCoreTests.aiVersionsAbsoluteLinkBoundariesAndRelativeEscape()",
        "ResourceCoreTests.ollamaAuditDeduplicatesBlobsAndBuildsNames()",
        "ResourceCoreTests.ollamaAuditReportsMissingBlobsPartialAndSkipsUnsafeOrBrokenManifests()",
        "ResourceCoreTests.ollamaAuditWithoutBlobsDirectoryReportsLowerBoundZero()",
        "ResourceCoreTests.ollamaCandidatesUseManifestAgeBoundaryAndIgnoreMissingDates()",
        "ResourceCoreTests.ollamaAuditHandlesEmptyRootsLimitAndDeadline()",
    ),
    "maintenance-audit": (
        "ResourceCoreTests.launchdAuditFindsMissingProgramsAndCountsCheckedAndUnverifiable()",
        "ResourceCoreTests.launchdAuditSeparatesMalformedUnreadableAndSkipsLinksAndNestedEntries()",
        "ResourceCoreTests.launchdAuditHandlesMissingEmptyAndUnreadableDirectories()",
        "ResourceCoreTests.launchdAuditHonorsLimitsAndDeadlineWithoutCrashing()",
        "ResourceCoreTests.launchdAuditNeverSurfacesEnvironmentOrExtraArguments()",
        "ResourceCoreTests.savedWindowStateUsesStrictThresholdAndSortsOldestFirst()",
        "ResourceCoreTests.savedWindowStateTreatsNonPositiveDaysAsZero()",
        "ResourceCoreTests.savedWindowStateSumsNestedFilesAndDoesNotFollowSymlinks()",
        "ResourceCoreTests.savedWindowStateHandlesMissingEmptyUnreadableRootsAndBounds()",
        "DesktopPresentationTests.MaintenanceAuditPagePreviewTests/previewShowsDeterministicSamplesWithoutReadingHost()",
        "DesktopPresentationTests.MaintenanceAuditPagePreviewTests/livePageStartsEmptyAndDoesNotAutoScan()",
    ),
    "local-cleanup-review": tuple("ResourceCoreTests." + name + "()" for name in [
        "trashReviewCountsNestedEntriesWithoutFollowingLinks",
        "trashReviewDistinguishesMissingAndEmptySources",
        "trashReviewNeverFollowsSourceSymlinksOrNonDirectories",
        "trashReviewBoundsEntryLimitAndDeadlineWithoutCrashing",
        "trashReviewUsesMetadataLogicalSizeWithoutReadingContent",
        "trashReviewMarksUnreadableEntriesSpecialFilesAndUnreadableRootPartial",
        "snapshotParseTypicalOutputSortsByDateDescendingAndDeduplicates",
        "snapshotParseRespectsInjectedCalendarTimeZone",
        "snapshotParseHeaderOnlyAndNoSnapshotsNoticeAreAvailableEmpty",
        "snapshotParseAcceptsHeaderlessSnapshotLines",
        "snapshotParseRejectsEmptyErrorAndUnexpectedHeaderOutputs",
        "snapshotLocalUsesOnlyReadOnlyCommandAndMapsSuccess",
        "snapshotLocalClampsTimeoutAndHandlesZeroBudget",
        "snapshotLocalMapsRunnerFailuresToUnavailableReports",
        "snapshotLocalCancellationPropagatesIntoRunner",
    ]) + tuple([
        "DesktopPresentationTests.AIReviewIntegrationTests/localCleanupReviewPreviewRendersBothSectionsOffscreen()",
    ]),
    "ai-history-residue": tuple("ResourceCoreTests." + name + "()" for name in [
        "historyArchiveScansFixedPathsWithMetadataAndStableOrder",
        "historyArchiveSkipsSymlinksAndSpecialFilesWithoutFollowing",
        "historyArchiveEmptyDirectoryFallsBackToDirectoryModificationTime",
        "historyArchiveMarksUnreadableNestedDirectoryPartial",
        "historyArchiveMarksDepthLimitPartial",
        "historyArchiveHonorsEntryLimitAndDeadline",
        "historyArchiveHandlesMissingAndNonDirectoryRoots",
        "uninstalledResidueListsExistingDataWithoutEvidenceInStableOrder",
        "uninstalledResidueSuppressesToolsWithAnyInstallEvidence",
        "uninstalledResidueTreatsBrokenEvidenceSymlinkAsAbsent",
        "uninstalledResidueDoesNotFollowDataSymlinks",
        "uninstalledResidueMeasuresNestedFilesAndSpecialEntriesPartial",
        "uninstalledResidueHonorsEntryLimitAndDeadline",
        "uninstalledResidueHandlesEmptyMissingAndLinkedHome",
    ]) + tuple(["DesktopPresentationTests.AIHistoryAndResidueViewTests/" + name + "()" for name in [
        "previewViewsShowFixedSamplesWithoutReadingHost",
        "liveViewsStartUnscannedAndDoNotAutoScan",
    ]]),
    "ai-occupancy": tuple("ResourceCoreTests." + name + "()" for name in [
        "fixedTargetsMapInjectedStatesAndKeepStableOrder",
        "allMissingTargetsArePathMissingWithoutProbing",
        "symlinkAndRegularFileTargetsAreNotFollowedOrProbed",
        "unreadableParentDirectoryIsUnknownWithoutProbing",
        "zeroBudgetMarksAllTargetsUnknownWithoutProbing",
        "probeConsumingBudgetMarksRemainingTargetsUnknownAndIncomplete",
        "preCancelledScanMarksAllTargetsUnknownWithoutProbing",
        "cancellationDuringProbeMarksCurrentAndRemainingTargetsUnknown",
        "reportNeverContainsPrivatePathsOrFileNames",
    ]) + tuple(["DesktopPresentationTests.AIDataOccupancyViewTests/" + name + "()" for name in [
        "occupancyPreviewShowsDeterministicSamplesWithoutReadingHost",
        "liveViewStartsEmptyAndDoesNotAutoScan",
    ]]),
    "ai-worktree": tuple("ResourceCoreTests." + name + "()" for name in [
        "worktreeScanUsesFixedContainerOrderAndSkipsLinkedAndNonDirectoryChildren",
        "worktreeScanSkipsLinkedOrNonDirectoryContainersAndHandlesMissingGitOrRunnerFailure",
        "statusParsingCoversCleanDirtyUntrackedMixedRenameAndMalformedOutput",
        "uniqueCommitsRequireRemoteRefsAndNeverTreatAllLocalHistoryAsUnique",
        "lockDetectionUsesGitdirLockedRegularFileAndStaysConservativeOnBadPaths",
        "submoduleConfigIsRegularFileOnlyAndNeverFollowsSymlinks",
        "idleThresholdUsesStrictBoundaryAndCompletedRequiresAllConditions",
        "reportIsDeterministicReadOnlyAndNeverLeaksHostPathsOrDiagnostics",
        "cancellationTimeoutAndDeadlineAreReportedConservativelyWithoutCrashing",
        "activityTimeoutsAndOutputLimitsKeepOtherIndependentReadings",
    ]) + tuple(["DesktopPresentationTests.AIWorktreeViewTests/" + name + "()" for name in [
        "worktreePreviewShowsDeterministicSamplesWithoutReadingHost",
        "worktreeLiveViewStartsEmptyAndDoesNotAutoScan",
    ]]),
    "uninstall-review": tuple("ResourceCoreTests." + name + "()" for name in [
        "AppRemnantExpansionTests/bundleIdentityCollectsMainAndHelperIdentifiersAndNames",
        "AppRemnantExpansionTests/scanUsesBundleNamesHelperIDsDiagnosticReportsAndMeasuresSizes",
        "remnantAuditMatchesExactBundleIDAndNameWithoutSimilarNames",
        "remnantAuditSkipsLinksAndHonorsEntryLimitAndZeroBudget",
        "remnantAuditHandlesMissingRootsInvalidNamesAndNameOnlyMatches",
        "copyProtectionFindsDuplicateBundleIDsIgnoringUnknownAndNameOnly",
        "copyProtectionGroupContainersMarkPossibleMatchesAndSkipLinks",
        "copyProtectionHandlesLinkedContainerRootAndZeroBudget",
        "installSourceClassifiesReceiptHomebrewConflictUnverifiedAndUnreadable",
        "installSourceDoesNotFollowLinkedPlistOrReceiptDirectoryAndBoundsPlist",
        "installSourceHonorsEntryLimitZeroBudgetAndStableEvidence",
        "changeAuditComparesVersionIdentityMissingAndUnreadable",
        "changeAuditEstablishesBaselineMapsProbeStatesAndSkipsMissingBundle",
        "changeAuditHandlesCancellationZeroBudgetAndDoesNotLeakMetadata",
        "browserProfileAuditClassifiesKindsAndSensitiveEvidenceWithoutReadingContent",
        "browserProfileAuditHonorsEntryLimitZeroBudgetAndSkipsNonProfileLinks",
        "configReferenceAuditFindsPathBundleIDAndNameWithTokenBoundaries",
        "configReferenceAuditSkipsLinksBinaryAndOversizedConfigs",
        "configReferenceAuditCapsReferencesAndHandlesZeroBudgetAndInvalidApp",
        "trashAuditListsOnlyRealAppDirectoriesWithMetadata",
        "trashAuditHandlesMissingLinkedTrashAndLimits",
    ]) + tuple(["DesktopPresentationTests.UninstallReviewViewTests/" + name + "()" for name in [
        "uninstallReviewPreviewShowsDeterministicSamplesWithoutReadingHost",
        "uninstallReviewLiveViewStartsEmptyAndDoesNotAutoScan",
    ]]),
    "control-surface-integration": (
        "DesktopPresentationTests.ControlSurfaceIntegrationTests/reopeningDeliversPendingPanelToNewWindowExactlyOnce()",
        "DesktopPresentationTests.ControlSurfaceIntegrationTests/localizedNavigationActuallyRendersDifferentGlyphsOffscreen()",
        "DesktopPresentationTests.notificationConsentThresholdsAndPreferencesUseAnIsolatedReceiver()",
        "DesktopPresentationTests.notificationDeliveryDoesNotLatchFailureOrTreatThresholdAsLow()",
    ),
    "volume-eject": tuple("DesktopPresentationTests.VolumeEjectTests/" + name + "()" for name in [
        "volumeEjectRequiresConfirmationAndRejectsSystemVolumes",
        "volumeEjectCallsUnmountAndReportsFailure",
    ]),
    "menu-panel-metrics": tuple("DesktopPresentationTests.MenuPanelMetricsTests/" + name + "()" for name in [
        "menuPanelMetricsReadsRealSnapshotFields",
        "menuPanelMetricsKeepsMissingReadingsUnavailable",
    ]),
    "privacy-notifications": tuple("DesktopPresentationTests.PrivacyNotificationTests/" + name + "()" for name in [
        "privacyNotificationsRequirePermissionAndPersist",
        "privacyNotificationsPostOnNewDeviceUseOnlyWhenEnabled",
    ]),
    "keyboard-accessibility": tuple("DesktopPresentationTests.KeyboardAccessibilityF186Tests/" + name + "()" for name in [
        "keyboardAdjacentNavigatesPrimarySettingsSoftwareAndNetworkGroups",
        "keyboardDestinationsAndAccessibilityMetadataCoverAllPrimaryAndAuxiliaryPages",
    ]),
    "self-update": tuple("DesktopPresentationTests.SelfUpdateTests/" + name + "()" for name in [
        "selfUpdateChecksLatestStableAndBetaByChannel",
        "selfUpdateReportsUpToDateFailureAndVersionComparison",
    ]),
    "permission-center": tuple("DesktopPresentationTests.PermissionCenterTests/" + name + "()" for name in [
        "permissionCenterRefreshesAllFiveScopes",
        "permissionCenterRequestsAccessibilityAndOpensSettings",
    ]),
    "menu-bar-status": tuple("DesktopPresentationTests.MenuBarStatusTests/" + name + "()" for name in [
        "menuBarStatusEnableTickDisableAndPersist",
        "menuBarStatusClickRoutingRespectsSwapPreference",
        "menuBarStatusReportsInstallFailure",
    ]),
    "app-control-preferences": tuple("DesktopPresentationTests.AppControlPreferencesTests/" + name + "()" for name in [
        "appControlPreferencesPersistLanguageAIEntryAndFastUninstall",
        "appControlPreferencesLaunchAtLoginAndDockIconUseBackends",
    ]),
    "desktop-version": (
        "ResourceCoreTests.desktopVersionUsesBundleStringAndFallsBackWhenMissing()",
    ),
    "main-menu-quick-actions": tuple("DesktopPresentationTests.MainMenuQuickActionTests/" + name + "()" for name in [
        "mainMenuQuickActionsDispatchEachActionAndRecordOutcome",
        "mainMenuQuickActionsPreserveBlockedAndFailedOutcomes",
        "mainMenuEntriesExposeAllQuickActionsAndUpdateRoute",
        "mainMenuStatusResolverReflectsActiveStatesAndUnavailableHardware",
        "menuActionFeedbackExplainsOutcomesWithoutHardwareHelperRoute",
    ]),
    "operation-queue-center": tuple("DesktopPresentationTests.OperationQueueCenterTests/" + name + "()" for name in [
        "queueRunsOperationsSeriallyInFIFOAndReportsActiveWait",
        "queueCancelsOnlyWaitingTickets",
        "operationQueuePreviewRendersOffscreenWithoutRunningOperations",
    ]),
    "ai-session-cleanup": tuple("DesktopPresentationTests.AISessionCleanupTests/" + name + "()" for name in [
        "sessionCleanupScansClaudeCodexPiAndMovesSelectedToTrash",
        "sessionCleanupRequiresConfirmationAndRevalidatesRetention",
        "sessionCleanupScansCursorTranscriptsOnly",
        "sessionCleanupSkipsSymlinksAndReportsIncomplete",
        "sessionCleanupPreviewRendersOffscreenWithoutReadingHost",
    ]),
    "display-power": tuple("DesktopPresentationTests.DisplayPowerTests/" + name + "()" for name in [
        "displayPowerTurnsOffOneAndKeepsAtLeastOneOn",
        "displayPowerRestoresAllAndReportsCaptureFailure",
        "displayPowerPreviewRendersOffscreenWithoutCapturingDisplays",
    ]),
    "external-display-control": tuple("DesktopPresentationTests.ExternalDisplayControlTests/" + name + "()" for name in [
        "externalDisplayControlDefaultsOffRequiresAccessibilityAndPersists",
        "externalDisplayControlAdjustsBrightnessVolumeAndMuteByPointerDisplay",
        "externalDisplayBackendUsesFixedHelperProtocol",
        "externalDisplayControlPreviewRendersOffscreenWithoutInstallingTap",
    ]),
    "hardware-helper-install": tuple("DesktopPresentationTests.HardwareHelperInstallTests/" + name + "()" for name in [
        "helperInstallerRequiresConfirmationRestoresBeforeReinstallAndRemove",
        "helperInstallerBlocksWhenRestoreFailsAndReportsFailure",
        "helperInstallerBackendUsesFixedAdminCommandsAndRequiresSource",
        "helperInstallerPreviewRendersOffscreenWithoutAdminPrompt",
    ]),
    "tool-db-conversation-cleanup": tuple("DesktopPresentationTests.ToolDatabaseConversationCleanupTests/" + name + "()" for name in [
        "toolDatabaseCleanupRequiresConfirmationAndCodexQuitThenClearsSelected",
        "toolDatabaseCleanupHandlesEmptyUnknownAndFailure",
        "toolDatabaseBackendParsesThreadsAndCreatesBackupBeforeDelete",
        "toolDatabaseCleanupPreviewRendersOffscreenWithoutReadingHost",
    ]),
    "physical-fan": tuple("DesktopPresentationTests.PhysicalFanTests/" + name + "()" for name in [
        "measuredZeroAndMissingAreDifferentAndNeverAnimate",
        "tierTargetsUseEachFanRangeAndVerifyBeforeHighlighting",
        "systemModeIsDistinctAndAllowsManualTakeover",
        "persistentSessionSwitchesTierAndRestoresOnlyWhenRequested",
        "activeCoolingStillOffersStrongAndAutoWithoutReenteringAuthorization",
        "controlReceiptDistinguishesAuthorizationWriteAndReadback",
        "unprivilegedReceiptReturnsTheShellStageWithoutLeakingOutput",
        "unprivilegedBrokerInvocationQuotesSessionArguments",
        "noAuthorizationUnderModuleVerification",
    ]),
    "hardware-helper-controls": tuple("DesktopPresentationTests.HardwareHelperControlTests/" + name + "()" for name in [
        "fanControlRejectsNonAutoWhenHelperUnavailable",
        "fanControlAppliesModesAutoRestoresAndReturnsToSystem",
        "batteryLimitEnablesTemporaryFullRestoresAndRejectsUnavailable",
        "hardwareHelperBackendUsesFixedProtocolAndMissingHelperIsNotApplicable",
        "hardwareHelperPreviewsRenderOffscreenWithoutCallingHelper",
    ]),
    "codex-image-cleanup": tuple("DesktopPresentationTests.CodexImageCleanupTests/" + name + "()" for name in [
        "codexImageScanListsOnlyUnreferencedSessionFolders",
        "codexImageExecuteMovesSelectedFolderAndRequiresConfirmation",
        "codexImageRechecksReferencesSkipsSymlinksAndBlocksUnsafePath",
        "codexImagePreviewRendersOffscreenWithoutReadingHost",
    ]),
    "periodic-maintenance": tuple("DesktopPresentationTests.PeriodicMaintenanceTests/" + name + "()" for name in [
        "periodicMaintenanceSkipsUnavailableUnconfirmedAndEmptyScopes",
        "periodicMaintenanceRunsSelectedScopesAndReportsFailure",
        "periodicMaintenanceBackendUsesFixedPeriodicCommand",
        "periodicMaintenancePreviewRendersOffscreenWithoutRunningCommand",
    ]),
    "wifi-low-latency": tuple("DesktopPresentationTests.WiFiLowLatencyTests/" + name + "()" for name in [
        "wifiLowLatencyRequiresConfirmationAndUpdatesState",
        "wifiLowLatencyBackendUsesFixedIfconfigCommand",
        "wifiLowLatencyPreviewRendersOffscreenWithoutTouchingSystem",
    ]),
    "disk-permission-repair": tuple("DesktopPresentationTests.DiskPermissionRepairTests/" + name + "()" for name in [
        "diskPermissionSkipsNormalAndBlocksUnknownOrUnconfirmed",
        "diskPermissionRunsRepairOnlyWhenNeededAndReportsFailure",
        "diskPermissionBackendUsesFixedDiskutilCommand",
        "diskPermissionPreviewRendersOffscreenWithoutRunningRepair",
    ]),
    "codex-project-cleanup": tuple("DesktopPresentationTests.CodexProjectCleanupTests/" + name + "()" for name in [
        "codexProjectScanFindsTwoLevelFoldersAndSkipsSymlinks",
        "codexProjectExecuteMovesSelectedFolderAndRequiresConfirmation",
        "codexProjectBlocksUnsafePathUnknownAndFailure",
        "codexProjectPreviewRendersOffscreenWithoutReadingHost",
    ]),
    "cursor-chat-cleanup": tuple("DesktopPresentationTests.CursorChatCleanupTests/" + name + "()" for name in [
        "cursorChatScanFindsFixedDatabasesAndSkipsSymlinks",
        "cursorChatExecuteRequiresConfirmationAndCursorQuitThenClearsSelected",
        "cursorChatBlocksUnsafePathUnknownAndFailure",
        "cursorChatPreviewRendersOffscreenWithoutReadingHost",
    ]),
    "ai-tool-db-vacuum": tuple("DesktopPresentationTests.AIToolDatabaseVacuumTests/" + name + "()" for name in [
        "databaseVacuumRequiresConfirmationChecksRunningAndCreatesBackup",
        "databaseVacuumBlocksHealthyNotSQLiteUnsafeAndSymlinkTargets",
        "databaseVacuumRecordsBackendFailure",
        "databaseVacuumPreviewRendersOffscreenWithoutReadingHost",
    ]),
    "ai-tool-uninstall": tuple("DesktopPresentationTests.AIToolUninstallTests/" + name + "()" for name in [
        "aiToolUninstallAppOnlyKeepsData",
        "aiToolUninstallRemovesSelectedUniqueDataAndKeepsSharedData",
        "aiToolUninstallBlocksRunningUnconfirmedUnsafeAndKeepsAppOnDataFailure",
        "aiToolUninstallPreviewRendersOffscreenWithoutReadingHost",
    ]),
    "claude-duplicate-cleanup": tuple("DesktopPresentationTests.AIClaudeDuplicateTests/" + name + "()" for name in [
        "claudeDuplicateScanKeepsNewestAndListsOlderCopies",
        "claudeDuplicateExecuteMovesSelectedToTrashAndRequiresConfirmation",
        "claudeDuplicateBlocksMissingOrChangedKeptCopy",
        "claudeDuplicatePreviewRendersOffscreenWithoutReadingHost",
    ]),
    "cleanup-selection": tuple("DesktopPresentationTests.CleanupSelectionTests/" + name + "()" for name in [
        "cleanupSelectionMovesHomeTargetsToTrashAndKeepsTrashItems",
        "cleanupSelectionRequiresSeparatePermanentConfirmationAndRejectsUnsafeTargets",
        "cleanupSelectionBlocksSymlinkEscapeAndDuplicatePlan",
        "cleanupSelectionPreviewRendersOffscreenWithoutTouchingFiles",
    ]),
    "batch-uninstall": tuple("DesktopPresentationTests.BatchUninstallTests/" + name + "()" for name in [
        "batchUninstallClearDataOnlyKeepsAppAndTrashesSelectedTargets",
        "batchUninstallRemovesAppAndDataAndBlocksRunningOrUnconfirmed",
        "batchUninstallBlocksSystemPathsSharedTargetsAndUnsafeTargets",
        "batchUninstallDirectTrashFallbackHandlesRootOwnedAppAndTccContainer",
        "batchUninstallFinderReceivesPathAsOneArgument",
        "batchUninstallFinderFallbackAndFailureReason",
        "batchUninstallPrivilegedFallbackHandlesProtectedApp",
        "batchUninstallPrivilegedCancellationReturnsReason",
        "batchUninstallRemovesAppWhenSelectedDataFails",
        "batchUninstallAppFailureLeavesSelectedDataUntouched",
        "batchUninstallPreviewRendersOffscreenWithoutScanningOrTrashing",
    ]),
    "optimize-audit": tuple("ResourceCoreTests." + name + "()" for name in [
        "quarantineAuditReadsOnlyCountWithReadOnlySQLiteArguments",
        "quarantineAuditSkipsMissingLinkedAndUnreadableDatabases",
        "quarantineAuditMapsRunnerFailuresTimeoutsAndCancellation",
        "spotlightRuleAuditSeparatesAppRulesFromSystemAndBuiltinRules",
        "spotlightRuleAuditHandlesMissingCorruptLinkedPreferencesAndIncompleteAppScan",
        "brokenPreferenceAuditFindsMalformedThirdPartyPlistsOnly",
        "brokenPreferenceAuditSkipsLinksOversizedUnreadableAndHonorsBounds",
        "sharedFileListAuditFindsMalformedListsAndSkipsRecentDocuments",
        "sharedFileListAuditHandlesLinksDepthOversizedAndLimits",
        "legacyOverridesAuditDetectsTruthyAppNapAndDiskImageKeys",
        "legacyOverridesAuditTreatsFalseWhitespaceAndCorruptPlistsConservatively",
        "mountedDiskImageAuditParsesImageMountPairsAndClassifiesCandidates",
        "mountedDiskImageAuditMapsRunnerFailuresTimeoutsAndCancellation",
        "quickLookCacheAuditMeasuresFixedTargetsWithoutFollowingLinks",
        "quickLookCacheAuditHandlesLinksEmptyUnreadableZeroAndLimits",
        "openWithRegistrationAuditFlagsMissingAppRolesAndKeepsAppleAndValidApps",
        "openWithRegistrationAuditHandlesCorruptLinkedPreferencesAndIncompleteAppScan",
        "notificationAuditReadsOldRecordCountAndSizeReadOnly",
        "notificationAuditSkipsMissingLinkedAndFallsBackToAlternatePath",
        "notificationAuditMapsRunnerFailuresTimeoutsAndCancellation",
        "databaseVacuumAuditClassifiesHealthyCandidateTooLargeAndNotSQLite",
        "databaseVacuumAuditSkipsLinksUnreadableAndHandlesLimits",
    ]) + tuple(["DesktopPresentationTests.OptimizeTaskAuditViewTests/" + name + "()" for name in [
        "optimizeTaskViewsPreviewShowDeterministicSamplesWithoutReadingHost",
        "optimizeTaskViewsLiveStartEmptyAndDoNotAutoScan",
        "optimizeTaskFollowupViewsPreviewShowDeterministicSamplesWithoutReadingHost",
        "optimizeTaskFollowupViewsLiveStartEmptyAndDoNotAutoScan",
        "optimizeTaskStorageViewsPreviewShowDeterministicSamplesWithoutReadingHost",
        "optimizeTaskStorageViewsLiveStartEmptyAndDoNotAutoScan",
    ]]),
    "maintenance-task-center": tuple("DesktopPresentationTests.MaintenanceTaskCenterTests/" + name + "()" for name in [
        "memoryCleanupSkipsNormalPressureAndRunsPurgeWhenLow",
        "maintenanceTaskCenterRunsSpecsAndBuildsGroupedReport",
        "maintenanceTaskCenterPreviewRendersOffscreenWithoutRunningTasks",
    ]),
    "process-stop": tuple("DesktopPresentationTests.ProcessStopTests/" + name + "()" for name in [
        "stopSendsSignalAfterIdentityMatches",
        "stopBlocksIdentityChangesMissingProtectedAndInvalidProcesses",
        "stopReportsSignalFailureAndStopsOnlyAllowedSelectedProcesses",
        "observePrunesDepartedProcessesAndOutcomes",
        "previewRendersOffscreenWithoutStoppingProcesses",
    ]),
    "command-line-updates": tuple("DesktopPresentationTests.CommandLineUpdateTests/" + name + "()" for name in [
        "commandLineUpdateRefreshQueueAndRetryFailed",
        "detectionExplainsRenamedFormulaWithoutReplayingStderr",
        "commandLineUpdateBlocksRunningToolAndHandlesRefreshFailure",
        "homebrewBackendParsesOutdatedJSONAndRunsFixedArguments",
        "commandLineUpdatePreviewRendersOffscreenWithoutRunningBrew",
    ]),
    "broken-login-items": tuple("DesktopPresentationTests.BrokenLoginItemCleanupTests/" + name + "()" for name in [
        "brokenLoginScanFiltersDomainsVolumesAndDuplicates",
        "brokenLoginRemoveStopsServiceTrashesPlistAndHandlesFailures",
        "brokenLoginViewPreviewRendersOffscreenWithoutScanning",
    ]),
    "quicklook-rebuild": tuple("DesktopPresentationTests.QuickLookCacheRebuildTests/" + name + "()" for name in [
        "quickLookRebuildControllerRunsActionsAndStoresOutcomes",
        "quickLookRebuildProcessBackendTrashesFixedCachesAndRunsFixedCommands",
        "quickLookRebuildProcessBackendRefusesSymlinksAndReportsCommandFailure",
        "quickLookCacheViewPreviewRendersOffscreenWithoutRunningRebuild",
    ]),
    "menu-bar-runner": tuple("DesktopPresentationTests.MenuBarRunnerTests/" + name + "()" for name in [
        "menuBarRunnerInstallsMenuPersistsAndUninstalls",
        "menuBarRunnerAnimationSpeedAndStaticRulesFollowLoadMotionAndIdle",
        "menuBarRunnerSettingsPreviewRendersOffscreenWithoutStatusItem",
    ]),
    "update-handoff": tuple("DesktopPresentationTests.UpdateHandoffTests/" + name + "()" for name in [
        "updateHandoffOpensAppStoreUpdatesPageAndReportsFailure",
        "appStoreUpdatePreviewRendersOffscreenWithoutOpeningStore",
        "appStoreUpdatePreviewSampleStillHasUpdateAvailable",
    ]),
    "finder-cut-move": tuple("DesktopPresentationTests.FinderCutMoveTests/" + name + "()" for name in [
        "finderCutEnableRequiresAccessibilityAndPersistsToggle",
        "finderCutCaptureAndPasteMoveAndKeepCutOnFailure",
        "finderCutRealMoveBackendMovesWithoutOverwritingInTempDirectory",
        "finderCutSettingPreviewRendersOffscreenWithoutInstallingTap",
    ]),
    "privacy-alerts": tuple("DesktopPresentationTests.PrivacyAlertControllerTests/" + name + "()" for name in [
        "privacyMicrophoneAlertDeduplicatesAndRespectsMuteRestore",
        "privacyCameraAlertFiresOnUsageEdgesOnlyWhenKnown",
        "privacyPreferencesPersistAndRejectInvalidBundleIDs",
        "privacyToolPreviewRendersOffscreenWithoutStartingMonitoring",
    ]),
    "startup-inventory": tuple("DesktopPresentationTests.StartupInventoryPageTests/" + name + "()" for name in [
        "previewScenariosMapToDeterministicSamples",
        "productionPageHasNoBundleResultUntilSelection",
        "productionSelectionScansFixtureBundleAndKeepsResult",
        "swappingBundleDoesNotWriteStaleResult",
        "cancelledBundleSelectionDropsPendingResult",
        "nonAppSelectionReportsIncompleteWithoutCrash",
        "pagesRenderOffscreenWithoutActivatingOrHostRead",
    ]),
    "startup-actions": tuple("DesktopPresentationTests.StartupItemActionTests/" + name + "()" for name in [
        "startupItemEligibilityAllowsOnlyValidUserAgentConfigs",
        "startupItemActionsCallBackendAndStoreOutcomes",
        "startupItemProcessBackendRefusesMissingAndSymlinkFiles",
        "startupInventoryPreviewShowsManagementColumnOffscreen",
    ]),
    "common-repair": tuple("DesktopPresentationTests.CommonRepairControllerTests/" + name + "()" for name in [
        "commonRepairRunsEachActionAndStoresOutcome",
        "commonRepairActionCopyAndOutcomeTitlesStayScoped",
        "commonRepairPreviewRendersOffscreenWithoutRunningCommands",
    ]),
    "global-shortcuts": tuple("DesktopPresentationTests.GlobalShortcutControllerTests/" + name + "()" for name in [
        "globalShortcutSetPerformsPersistsAndClears",
        "globalShortcutDetectsResolvesConflictsAndResetsAll",
        "globalShortcutKeyMapRoundTripsSupportedKeysAndModifiers",
        "globalShortcutSettingsPreviewRendersWithoutRegisteringRealHotKeys",
    ]),
    "desktop-visibility": tuple("DesktopPresentationTests.DesktopVisibilityControllerTests/" + name + "()" for name in [
        "desktopVisibilityHidesAndRestoresOriginalWidgetSetting",
        "desktopVisibilityRestoresAcrossControllerRestartUsingSavedBackup",
        "desktopVisibilityRollsBackWhenFinderRestartOrWriteFails",
        "desktopVisibilityPreviewRendersOffscreenWithoutCommandExecution",
    ]),
    "clean-screen": tuple("DesktopPresentationTests.CleanScreenControllerTests/" + name + "()" for name in [
        "cleanScreenStartsTimedShowsOverlayAndExitsByTimer",
        "cleanScreenExitsManuallyByOverlayCallbackOrDirectCall",
        "cleanScreenPermissionRefreshStartsAndStopsKeyBlocking",
        "cleanScreenHandlesPresenterAndBlockerFailures",
        "cleanScreenPreviewRendersOffscreenWithoutCreatingOverlay",
    ]),
    "keep-awake": tuple("DesktopPresentationTests.KeepAwakeControllerTests/" + name + "()" for name in [
        "keepAwakeControllerAcquiresAndReleasesPowerAssertionsByTarget",
        "keepAwakeControllerPausesAndResumesAssertionsOnBatteryAndThermal",
        "keepAwakeControllerReportsAssertionFailuresWithoutLeavingActiveState",
        "keepAwakePreviewRendersOffscreenWithoutCreatingRealAssertions",
    ]),
    "desktop-hardware-models": tuple("ResourceCoreTests." + name + "()" for name in [
        "desktopVisibilityHideRestoresOriginalWidgetSetting",
        "displayPowerPlanKeepsOneDisplayOnAndRejectsUnknown",
        "fanControlStateAppliesModesRestoresOnCoolDownAndRejectsUnavailable",
        "batteryChargeLimitLimitsEnablesTempFullAndRestoresDefault",
        "batteryChargeLimitRejectsUnavailableAndTempFullWithoutLimit",
    ]),
    "system-tools-models": tuple("ResourceCoreTests." + name + "()" for name in [
        "keepAwakeStartsTimedContinuousAndExpires",
        "keepAwakePausesLowBatteryLidOverheatAndResumes",
        "cleanScreenSessionTimerManualExitAndPermission",
        "cleanScreenRejectsInvalidDurationsAndDuplicateStart",
        "privacyAlertPrefsMuteRestorePerAppAndDevice",
        "privacyAlertPrefsPersistenceIsolatedAndFiltersInvalid",
        "globalShortcutNormalizesAndRejectsInvalidCombos",
        "shortcutConfigurationDetectsConflictsResetsAndResolves",
        "shortcutCatalogActionsAndTitlesStable",
    ]),
    "update-models": tuple("ResourceCoreTests." + name + "()" for name in [
        "updateHandoffPlansDirectInstallWhenPackageVerifiedAndNewer",
        "updateHandoffFallsBackToSystemInstallerVendorUpdaterWebsiteOrManual",
        "updateHandoffRespectsAppStoreHomebrewAndUnknownSources",
        "commandLinePlannerQueuesSupportedToolsAndMarksRunningForClose",
        "commandLinePlannerSkipsMissingVersionsDuplicatesAndUnsupportedTools",
        "batchUpdateTrackerHandlesProgressNeedsCloseAndRetry",
        "batchUpdateTrackerKeepsChannelFailuresIndependent",
        "batchUpdateTrackerRejectsInvalidTransitionsAndCancelsUnfinished",
    ]),
    "planning-models": tuple("ResourceCoreTests." + name + "()" for name in [
        "uninstallBatchPlannerBuildsMixedConfirmedBatchWithoutRemovingClearDataApp",
        "uninstallBatchPlannerRequiresConfirmationAndDataTargetsForClearDataOnly",
        "uninstallBatchPlannerRejectsInvalidDuplicateAndUnsafeInputs",
        "uninstallBatchPlannerFlagsSharedTargetsAndEmptyBatch",
        "cleanupSelectionPlannerBuildsMixedTrashAndPermanentPlan",
        "cleanupSelectionPlannerRejectsUnsafeAndTopLevelTargets",
        "cleanupSelectionPlannerRequiresSeparatePermanentConfirmationAndFlagsDuplicates",
        "maintenanceReportGroupsOutcomesInFixedOrderAndCounts",
        "maintenanceReportHandlesEmptyResultsAndCounts",
        "processGuardAllowsVerifiedUserProcessAndWarnsOnForceQuit",
        "processGuardBlocksProtectedServicesMissingAndChangedIdentity",
    ]),
    "operation-queue": tuple("ResourceCoreTests." + name + "()" for name in [
        "operationQueueRunsFirstImmediatelyAndQueuesConflictsFIFO",
        "operationQueueRejectsInvalidFinishAndOnlyCancelsQueuedTickets",
        "operationQueueKindsHaveStableLabelsAndSnapshotHelpers",
    ]),
    "cache-removal": tuple("ResourceCoreTests." + name + "()" for name in [
        "cacheRemovalPreferenceDefaultsAndUnknownValuesFallBackToTrash",
        "cacheRemovalPreferencePersistsInIsolatedDefaults",
    ]) + (
        "DesktopPresentationTests.CacheRemovalSettingsViewTests/cacheRemovalSettingsExposeLivePickerAndPreviewDoesNotWriteStandardDefaults()",
    ),
    "parallels-vm": tuple("ResourceCoreTests." + name + "()" for name in [
        "parallelsVMDiskAuditFindsDefaultVMsAndMeasuresDiskSizes",
        "parallelsVMDiskAuditSkipsLinkedDisksHandlesBudgetAndLinkedRoots",
    ]) + tuple(["DesktopPresentationTests.ParallelsVMDiskViewTests/" + name + "()" for name in [
        "parallelsVMViewPreviewShowsDeterministicSampleWithoutReadingHost",
        "parallelsVMViewLiveStartsEmptyAndDoesNotAutoScan",
    ]]),
    "app-behavior": tuple("DesktopPresentationTests.AppBehaviorPreferencesTests/" + name + "()" for name in [
        "preferenceDefaultsOffAndPersistsExplicitValues",
        "wrongTypedOrMissingValuesFallBackToOff",
        "separateSuitesKeepIndependentValues",
        "quitBehaviorMapsPreferenceToMenuEntriesAndActions",
        "generalSettingsExposeLiveQuitWindowToggleInPlace",
        "previewSettingsRendersOffscreenWithoutWritingStandardPreference",
    ]),
}
GO = {"analyze-go": "./cmd/analyze", "status-go": "./cmd/status"}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("modules", nargs="*", metavar="模块")
    parser.add_argument("--list", action="store_true", help="列出模块及验证范围，不编译、不执行")
    args = parser.parse_args()
    if args.list:
        if args.modules:
            parser.error("--list 不接受模块参数")
        for name, cases in SWIFT.items():
            print(f"{name}: {len(cases)} 个精确匹配的 Swift 用例")
        for name, directory in GO.items():
            print(f"{name}: {directory}（不递归）")
        return 0
    if not args.modules:
        parser.error("必须指定模块；用 --list 查看范围")
    unknown = sorted(set(args.modules).difference(SWIFT, GO))
    if unknown:
        parser.error("未登记模块：" + ", ".join(unknown) + "；用 --list 查看范围")
    modules = tuple(dict.fromkeys(args.modules))
    env = dict(os.environ, MOLE_TEST_NO_AUTH="1")
    if "network-speed-live" in modules:
        env["RESOURCE_LIVE_SPEED"] = "1"
    if "software-updates-live" in modules:
        env["RESOURCE_LIVE_UPDATE_REPLICA"] = "1"
    if "optimize-scan-live" in modules:
        env["RESOURCE_OPTIMIZE_LIVE"] = "1"
    env.setdefault("TERM", "xterm-256color")
    # Scope must be determined by this tool, not ambient test-runner flags.
    package = ROOT / "desktop"
    local = package / ".build" / "verification"
    swift_paths = ["--package-path", str(package), "--config-path", str(local / "config"),
                   "--security-path", str(local / "security"), "--cache-path", str(local / "cache")]
    base = ["swift", "test", *swift_paths]
    chosen = tuple(dict.fromkeys(case for m in modules if m in SWIFT for case in SWIFT[m]))
    if chosen:
        # Build test targets without running any case, then verify the mapping against discovery.
        subprocess.run(["swift", "build", *swift_paths, "--build-tests"],
                       cwd=ROOT, env=env, check=True)
        discovered = subprocess.check_output(base + ["--skip-build", "--disable-xctest", "list"],
                                             cwd=ROOT, env=env, text=True).splitlines()
        expected = sorted(case.rsplit(".", 1)[-1].rsplit("/", 1)[-1].removesuffix("()") for case in chosen)
        # SwiftPM's filter matches a substring of the specifier. Resolve the literal
        # names against the complete discovery list first and refuse any overlap.
        selector = "|".join(map(re.escape, expected))
        matched = {case for case in discovered if re.search(selector, case)}
        if matched != set(chosen) or len(set(expected)) != len(expected):
            missing = sorted(set(chosen) - matched)
            extra = sorted(matched - set(chosen))
            raise ValueError(f"用例清单有变化，未运行任何 Swift 测试；缺失：{missing}；多匹配：{extra}")
        print("本次只运行以下 Swift 用例：\n" + "\n".join(chosen), flush=True)
        proc = subprocess.Popen(base + ["--skip-build", "--disable-xctest", "--no-parallel", "--filter", selector],
                                cwd=ROOT, env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        with proc.stdout as output:
            lines = []
            for line in output:
                print(line, end="", flush=True)
                lines.append(line)
        result = proc.wait()
        if result:
            return result
        # An empty match may exit 0. Verify exact started/passed cases, not just exit status.
        started = re.findall(r"(?m)^◇ Test (\w+)\(\) started\.$", "".join(lines))
        passed = re.findall(r"(?m)^✔ Test (\w+)\(\) passed after ", "".join(lines))
        if sorted(started) != expected or sorted(passed) != expected:
            raise ValueError("实际执行或通过的 Swift 用例与指定范围不一致；不得记为通过")
    for module in modules:
        if module in GO:
            print(f"本次 Go 验证仅运行 {GO[module]}（不递归）", flush=True)
            subprocess.run(["go", "test", GO[module]], cwd=ROOT, env=env, check=True)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except subprocess.CalledProcessError as error:
        sys.exit(error.returncode or 1)
    except (OSError, ValueError) as error:
        print(f"模块验证失败：{error}", file=sys.stderr)
        sys.exit(1)
