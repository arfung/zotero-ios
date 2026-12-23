//
//  AttachmentDownloader.swift
//  Zotero
//
//  Created by Michal Rentka on 11/06/2020.
//  Copyright © 2020 Corporation for Digital Scholarship. All rights reserved.
//

import BackgroundTasks
import UIKit

import Alamofire
import CocoaLumberjackSwift
import RealmSwift
import RxSwift
import ZIPFoundation

final class AttachmentDownloader: NSObject {
    enum Error: Swift.Error {
        case incompatibleAttachment
        case zipDidntContainRequestedFile
        case cantUnzipSnapshot
        case invalidZipDownload
        case cancelled
    }

    struct Update {
        enum Kind {
            case progress
            case ready(compressed: Bool?)
            case failed(Swift.Error)
            case cancelled

            var isProgress: Bool {
                switch self {
                case .progress:
                    return true

                case .ready, .failed, .cancelled:
                    return false
                }
            }
        }

        let key: String
        let parentKey: String?
        let libraryId: LibraryIdentifier
        let kind: Kind

        init(key: String, parentKey: String?, libraryId: LibraryIdentifier, kind: Kind) {
            self.key = key
            self.parentKey = parentKey
            self.libraryId = libraryId
            self.kind = kind
        }

        fileprivate init(download: Download, kind: Kind) {
            self.key = download.key
            self.parentKey = download.parentKey
            self.libraryId = download.libraryId
            self.kind = kind
        }
    }

    struct Download: Hashable {
        let key: String
        let parentKey: String?
        let libraryId: LibraryIdentifier
    }

    private struct EnqueuedDownload {
        let download: Download
        let file: File
        let progress: Progress
        let extractAfterDownload: Bool
        let retryIfNeeded: Bool
    }

    /// Task identifiers are unique only within one session, so the session is a part of the key.
    private struct TaskKey: Hashable {
        let id: Int
        let inForeground: Bool
    }

    private struct ActiveDownload {
        let taskKey: TaskKey
        /// Available for tasks created in this app run, `nil` for tasks restored from the background session.
        let task: URLSessionTask?
        let file: File
        let progress: Progress
        let extractAfterDownload: Bool
        let retryIfNeeded: Bool
        let logData: ApiLogger.StartData?
        let attempt: Int
    }

    private struct Extraction {
        let progress: Progress
        let observer: NSKeyValueObservation
    }

    private static let maxConcurrentDownloads = 4
    private static let signedFileHost = "files.zotero.net"
    private static let sessionId = "AttachmentDownloaderBackgroundSession"
    /// How long a single download has to take before the continued processing task is requested for it.
    private static let continuedTaskSingleDownloadDelay: DispatchTimeInterval = .seconds(4)
    private let userId: Int
    private unowned let apiClient: ApiClient
    private unowned let fileStorage: FileStorage
    private unowned let dbStorage: DbStorage
    private unowned let webDavController: WebDavController
    private let accessQueue: DispatchQueue
    private let dbQueue: DispatchQueue
    private let unzipQueue: DispatchQueue
    private let disposeBag: DisposeBag
    let observable: PublishSubject<Update>

    /// Background session. Transfers run in a system daemon, so they survive suspension of the app, but each file is considerably slower to start and finish.
    private var session: URLSession!
    /// In-process session. Used while the app is running (in foreground, or in background with a continued processing task), because it's much faster for many files.
    private var foregroundSession: URLSession!
    private var queue: [EnqueuedDownload]
    private var activeDownloads: [Download: ActiveDownload]
    private var taskKeyToDownload: [TaskKey: Download]
    private var isAppInBackground: Bool
    /// `BGContinuedProcessingTask` (iOS 26+) which keeps the app running in background and shows download progress in a Live Activity.
    private var continuedTask: AnyObject?
    private var continuedTaskRequested: Bool
    private var continuedTaskUnavailable: Bool
    /// Whether a check is scheduled for a single download, which asks for the continued processing task only if it takes long.
    private var continuedTaskDelayScheduled: Bool
    private var pendingRetryCount: Int
    private var extractions: [Download: Extraction]
    private var totalCount: Int
    private var errors: [Download: Swift.Error]
    private var initialErrors: [Int: Swift.Error]
    private var batchProgress: Progress?
    private var backgroundCompletionHandler: (() -> Void)?

    var batchData: (Progress?, Int, Int) {
        var progress: Progress?
        var totalBatchCount = 0
        var remainingBatchCount = 0

        self.accessQueue.sync { [weak self] in
            guard let self else { return }
            progress = batchProgress
            remainingBatchCount = queue.count + activeDownloads.count
            totalBatchCount = totalCount
        }

        return (progress, remainingBatchCount, totalBatchCount)
    }

    init(userId: Int, apiClient: ApiClient, fileStorage: FileStorage, dbStorage: DbStorage, webDavController: WebDavController) {
        self.userId = userId
        self.fileStorage = fileStorage
        self.apiClient = apiClient
        self.dbStorage = dbStorage
        self.webDavController = webDavController
        queue = []
        activeDownloads = [:]
        taskKeyToDownload = [:]
        #if MAINAPP
        isAppInBackground = Thread.isMainThread && UIApplication.shared.applicationState == .background
        #else
        isAppInBackground = false
        #endif
        continuedTaskRequested = false
        continuedTaskUnavailable = false
        continuedTaskDelayScheduled = false
        pendingRetryCount = 0
        extractions = [:]
        totalCount = 0
        errors = [:]
        initialErrors = [:]
        accessQueue = DispatchQueue(label: "org.zotero.AttachmentDownloader.AccessQueue", qos: .userInteractive, attributes: .concurrent)
        dbQueue = DispatchQueue(label: "org.zotero.AttachmentDownloader.DbQueue", qos: .userInteractive)
        unzipQueue = DispatchQueue(label: "org.zotero.AttachmentDownloader.UnzipQueue", qos: .userInteractive, attributes: .concurrent)
        observable = PublishSubject()
        disposeBag = DisposeBag()

        super.init()

        #if TESTING
        let configuration = URLSessionConfiguration.default
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        foregroundSession = session
        #else
        foregroundSession = URLSessionCreator.createForegroundDownloadSession(delegate: self, httpMaximumConnectionsPerHost: Self.maxConcurrentDownloads)
        session = URLSessionCreator.createDownloadSession(for: Self.sessionId, delegate: self, httpMaximumConnectionsPerHost: Self.maxConcurrentDownloads)
        session.getAllTasks { [weak self] tasks in
            guard let self else { return }
            let tasksGroupedByIdentifier = Dictionary(grouping: tasks, by: { $0.taskIdentifier })
            resumeDownloads(tasksGroupedByIdentifier: tasksGroupedByIdentifier, downloader: self)
        }
        #endif

        NotificationCenter.default
            .rx
            .notification(.attachmentFileDeleted)
            .observe(on: MainScheduler.instance)
            .subscribe(onNext: { [weak self] notification in
                guard let self, let notification = notification.object as? AttachmentFileDeletedNotification else { return }
                handleDeletedAttachments(notification: notification, downloader: self)
            })
            .disposed(by: disposeBag)

        #if MAINAPP && !TESTING
        // Subscribed without a scheduler, so that the handlers run synchronously while the app still has time to hand downloads over.
        NotificationCenter.default
            .rx
            .notification(UIApplication.didEnterBackgroundNotification)
            .subscribe(onNext: { [weak self] _ in
                self?.appDidEnterBackground()
            })
            .disposed(by: disposeBag)

        NotificationCenter.default
            .rx
            .notification(UIApplication.willEnterForegroundNotification)
            .subscribe(onNext: { [weak self] _ in
                self?.appWillEnterForeground()
            })
            .disposed(by: disposeBag)

        NotificationCenter.default
            .rx
            .notification(UIApplication.didBecomeActiveNotification)
            .subscribe(onNext: { [weak self] _ in
                guard let self else { return }
                accessQueue.async(flags: .barrier) { [weak self] in
                    self?.requestContinuedTaskIfNeeded()
                }
            })
            .disposed(by: disposeBag)
        #endif

        func resumeDownloads(tasksGroupedByIdentifier: [Int: [URLSessionTask]], downloader: AttachmentDownloader) {
            let taskIds = Set(tasksGroupedByIdentifier.keys)
            downloader.dbQueue.async { [weak downloader] in
                guard let downloader else { return }
                let (cancelledTaskIds, activeDownloads, downloadsToRestore) = loadDatabaseDownloads(
                    existingTaskIds: taskIds,
                    dbStorage: downloader.dbStorage,
                    dbQueue: downloader.dbQueue,
                    fileStorage: downloader.fileStorage
                )

                DDLogInfo("AttachmentDownloader: cancel stored downloads - \(cancelledTaskIds.count)")
                for taskId in cancelledTaskIds {
                    tasksGroupedByIdentifier[taskId]?.forEach { $0.cancel() }
                }

                guard !activeDownloads.isEmpty || !downloadsToRestore.isEmpty else { return }

                downloader.accessQueue.async(flags: .barrier) { [weak downloader] in
                    guard let downloader else { return }

                    DDLogInfo("AttachmentDownloader: cache downloads in progress - \(activeDownloads.count); restore downloads - \(downloadsToRestore.count)")

                    let failedDownloads = storeDownloadData(for: activeDownloads, downloader: downloader)
                    downloader.queue = downloadsToRestore

                    for download in activeDownloads {
                        if let (download, error) = failedDownloads.first(where: { $0.0 == download.1.download }) {
                            downloader.observable.on(.next(Update(download: download, kind: .failed(error))))
                        } else {
                            downloader.observable.on(.next(Update(download: download.1.download, kind: .progress)))
                        }
                    }
                    for download in downloadsToRestore {
                        downloader.addProgressToBatchProgress(progress: download.progress)
                        downloader.observable.on(.next(Update(download: download.download, kind: .progress)))
                    }

                    downloader.startNextDownloadIfPossible()

                    guard !failedDownloads.isEmpty else { return }

                    downloader.dbQueue.async { [weak downloader] in
                        guard let downloader else { return }
                        do {
                            let requests = failedDownloads.map({ DeleteDownloadDbRequest(key: $0.0.key, libraryId: $0.0.libraryId) })
                            try downloader.dbStorage.perform(writeRequests: requests, on: downloader.dbQueue)
                        } catch let error {
                            DDLogError("AttachmentDownloader: can't update downloads - \(error)")
                        }
                    }
                }
            }

            @Sendable func loadDatabaseDownloads(existingTaskIds: Set<Int>, dbStorage: DbStorage, dbQueue: DispatchQueue, fileStorage: FileStorage) -> (Set<Int>, [(Int, EnqueuedDownload)], [EnqueuedDownload]) {
                var cancelledTaskIds: Set<Int> = []
                var activeDownloads: [(Int, EnqueuedDownload)] = []
                var downloadsToRestore: [EnqueuedDownload] = []

                do {
                    var toDelete: [Download] = []
                    let downloads = try dbStorage.perform(request: ReadAllDownloadsDbRequest(), on: dbQueue)
                    for rDownload in downloads {
                        guard let libraryId = rDownload.libraryId else { continue }

                        let download = Download(key: rDownload.key, parentKey: rDownload.parentKey, libraryId: libraryId)

                        guard let attachmentItem = try? dbStorage.perform(request: ReadItemDbRequest(libraryId: libraryId, key: rDownload.key), on: dbQueue),
                              let attachment = AttachmentCreator.attachment(for: attachmentItem, fileStorage: fileStorage, urlDetector: nil),
                              let file = attachment.file
                        else {
                            // Attachment item doesn't exist anymore, cancel download
                            toDelete.append(download)
                            if let taskId = rDownload.taskId {
                                cancelledTaskIds.insert(taskId)
                            }
                            continue
                        }

                        let enqueuedDownload = EnqueuedDownload(download: download, file: file, progress: Progress(), extractAfterDownload: false, retryIfNeeded: true)
                        if let taskId = rDownload.taskId, existingTaskIds.contains(taskId) {
                            // Download is ongoing, cache data
                            activeDownloads.append((taskId, enqueuedDownload))
                        } else {
                            // Download was cancelled by OS, restart download
                            downloadsToRestore.append(enqueuedDownload)
                        }
                    }

                    let requests = toDelete.map({ DeleteDownloadDbRequest(key: $0.key, libraryId: $0.libraryId) })
                    try dbStorage.perform(writeRequests: requests, on: dbQueue)
                } catch let error {
                    DDLogError("AttachmentDownloader: can't load downloads - \(error)")
                }

                return (cancelledTaskIds, activeDownloads, downloadsToRestore)
            }

            @Sendable func storeDownloadData(for downloads: [(Int, EnqueuedDownload)], downloader: AttachmentDownloader) -> [(Download, Swift.Error)] {
                var failed: [(Download, Swift.Error)] = []
                for (taskId, enqueuedDownload) in downloads {
                    DDLogInfo("AttachmentDownloader: cached \(taskId); \(enqueuedDownload.download.key); (\(enqueuedDownload.download.parentKey ?? "-")); \(enqueuedDownload.download.libraryId)")
                    let progress = Progress(totalUnitCount: 100)
                    downloader.addProgressToBatchProgress(progress: progress)
                    if let error = downloader.initialErrors[taskId] {
                        downloader.errors[enqueuedDownload.download] = error
                        progress.completedUnitCount = 100
                        failed.append((enqueuedDownload.download, error))
                        continue
                    }
                    let taskKey = TaskKey(id: taskId, inForeground: false)
                    downloader.activeDownloads[enqueuedDownload.download] = ActiveDownload(
                        taskKey: taskKey,
                        task: nil,
                        file: enqueuedDownload.file,
                        progress: progress,
                        extractAfterDownload: false,
                        retryIfNeeded: true,
                        logData: nil,
                        attempt: 0
                    )
                    downloader.taskKeyToDownload[taskKey] = enqueuedDownload.download
                }
                return failed
            }
        }

        func handleDeletedAttachments(notification: AttachmentFileDeletedNotification, downloader: AttachmentDownloader) {
            switch notification {
            case .individual(let key, let parentKey, let libraryId):
                downloader.cancel(key: key, parentKey: parentKey, libraryId: libraryId)

            case .allForItems(let keys, let libraryId):
                downloader.dbQueue.async { [weak downloader] in
                    guard let downloader else { return }
                    do {
                        let downloads = try downloader.dbStorage.perform(request: DeleteDownloadsDbRequest(keys: keys, libraryId: libraryId), on: downloader.dbQueue)
                        downloader.cancel(downloads: downloads)
                    } catch let error {
                        DDLogError("AttachmentDownloader: can't delete downloads for \(keys); \(libraryId) - \(error)")
                    }
                }

            case .library(let libraryId):
                downloader.dbQueue.async { [weak downloader] in
                    guard let downloader else { return }
                    do {
                        let downloads = try downloader.dbStorage.perform(request: DeleteLibraryDownloadsDbRequest(libraryId: libraryId), on: downloader.dbQueue)
                        downloader.cancel(downloads: downloads)
                    } catch let error {
                        DDLogError("AttachmentDownloader: can't delete downloads for \(libraryId) - \(error)")
                    }
                }

            case .all:
                downloader.cancelAll()
            }
        }
    }

    // MARK: - Actions

    func handleEventsForBackgroundURLSession(with identifier: String, completionHandler: @escaping () -> Void) -> Bool {
        guard identifier == Self.sessionId else { return false }
        DDLogInfo("AttachmentDownloader: handle events for background url session \(identifier)")
        backgroundCompletionHandler = completionHandler
        return true
    }

    func batchDownload(attachments: [(Attachment, String?)]) {
        accessQueue.async(flags: .barrier) { [weak self] in
            guard let self else { return }

            var downloads: [EnqueuedDownload] = []
            for (attachment, parentKey) in attachments {
                switch attachment.type {
                case .url: break

                case .file(let filename, let contentType, let location, let linkType, _):
                    switch linkType {
                    case .linkedFile:
                        break

                    case .importedFile, .importedUrl, .embeddedImage:
                        switch location {
                        case .local:
                            break

                        case .remote, .remoteMissing, .localAndChangedRemotely:
                            DDLogInfo("AttachmentDownloader: batch download remote\(location == .remoteMissing ? "ly missing" : "") file \(attachment.key)")
                            let file = Files.attachmentFile(in: attachment.libraryId, key: attachment.key, filename: filename, contentType: contentType)
                            let progress = Progress(totalUnitCount: 100)
                            let download = Download(key: attachment.key, parentKey: parentKey, libraryId: attachment.libraryId)
                            addProgressToBatchProgress(progress: progress)
                            downloads.append(EnqueuedDownload(download: download, file: file, progress: progress, extractAfterDownload: false, retryIfNeeded: true))
                        }
                    }
                }
            }

            dbQueue.async { [weak self] in
                guard let self else { return }
                do {
                    let requests: [DbRequest] = downloads.map({ CreateEditDownloadDbRequest(taskId: nil, key: $0.download.key, parentKey: $0.download.parentKey, libraryId: $0.download.libraryId) })
                    try dbStorage.perform(writeRequests: requests, on: dbQueue)
                } catch let error {
                    DDLogError("AttachmentDownloader: couldn't store downloads to db - \(error)")
                }
            }

            queue.append(contentsOf: downloads)
            for download in downloads {
                observable.on(.next(Update(download: download.download, kind: .progress)))
            }
            startNextDownloadIfPossible()
        }
    }

    func downloadIfNeeded(attachment: Attachment, parentKey: String?, retryIfNeeded: Bool = true) {
        switch attachment.type {
        case .url:
            DDLogInfo("AttachmentDownloader: open url \(attachment.key)")
            observable.on(.next(Update(key: attachment.key, parentKey: parentKey, libraryId: attachment.libraryId, kind: .ready(compressed: nil))))

        case .file(let filename, let contentType, let location, let linkType, let compressed):
            switch linkType {
            case .linkedFile:
                DDLogWarn("AttachmentDownloader: tried opening linkedFile or embeddedImage \(attachment.key)")
                observable.on(.next(Update(key: attachment.key, parentKey: parentKey, libraryId: attachment.libraryId, kind: .failed(Error.incompatibleAttachment))))

            case .importedFile, .importedUrl, .embeddedImage:
                switch location {
                case .local:
                    if compressed {
                        let file = Files.attachmentFile(in: attachment.libraryId, key: attachment.key, filename: filename, contentType: contentType)
                        extract(zipFile: file.copy(withExt: "zip"), toFile: file, download: Download(key: attachment.key, parentKey: parentKey, libraryId: attachment.libraryId))
                    } else {
                        DDLogInfo("AttachmentDownloader: open local file \(attachment.key)")
                        observable.on(.next(Update(key: attachment.key, parentKey: parentKey, libraryId: attachment.libraryId, kind: .ready(compressed: false))))
                    }

                case .remote, .remoteMissing:
                    DDLogInfo("AttachmentDownloader: download remote\(location == .remoteMissing ? "ly missing" : "") file \(attachment.key)")
                    let file = Files.attachmentFile(in: attachment.libraryId, key: attachment.key, filename: filename, contentType: contentType)
                    download(file: file, key: attachment.key, parentKey: parentKey, libraryId: attachment.libraryId)

                case .localAndChangedRemotely:
                    let file = Files.attachmentFile(in: attachment.libraryId, key: attachment.key, filename: filename, contentType: contentType)
                    if file.ext == "pdf" && fileStorage.has(file) && !fileStorage.isPdf(file: file) {
                        // Check whether downloaded file is actually a PDF, otherwise remove it. Fixes #483.
                        removeDerivedSidecars(for: file.createUrl(), using: fileStorage.fileManager)
                        try? fileStorage.remove(file)
                        DDLogInfo("AttachmentDownloader: download remote file \(attachment.key). Fixed local PDF.")
                    } else {
                        DDLogInfo("AttachmentDownloader: download local file with remote change \(attachment.key)")
                    }
                    download(file: file, key: attachment.key, parentKey: parentKey, libraryId: attachment.libraryId)
                }
            }
        }

        func download(file: File, key: String, parentKey: String?, libraryId: LibraryIdentifier) {
            dbQueue.async { [weak self] in
                guard let self else { return }
                do {
                    let request = CreateEditDownloadDbRequest(taskId: nil, key: key, parentKey: parentKey, libraryId: libraryId)
                    try dbStorage.perform(request: request, on: dbQueue)
                } catch let error {
                    DDLogError("AttachmentDownloader: couldn't store download to db - \(error)")
                }
            }

            accessQueue.async(flags: .barrier) { [weak self] in
                guard let self else { return }

                DDLogInfo("AttachmentDownloader: enqueue \(key)")

                let progress = Progress(totalUnitCount: 100)
                addProgressToBatchProgress(progress: progress)
                let download = EnqueuedDownload(
                    download: Download(key: key, parentKey: parentKey, libraryId: libraryId),
                    file: file,
                    progress: progress,
                    extractAfterDownload: true,
                    retryIfNeeded: retryIfNeeded
                )
                queue.insert(download, at: 0)
                observable.on(.next(Update(download: download.download, kind: .progress)))
                startNextDownloadIfPossible()
            }
        }
    }

    func downloadIfNeeded(attachment: Attachment, parentKey: String?, scheduler: SchedulerType = MainScheduler.instance, completion: @escaping (Result<(), Swift.Error>) -> Void) {
        observable
            .observe(on: scheduler)
            .filter { update in
                guard update.libraryId == attachment.libraryId && update.key == attachment.key else { return false }
                switch update.kind {
                case .cancelled, .failed, .ready:
                    return true

                case .progress:
                    return false
                }
            }
            .first()
            .subscribe { update in
                guard let update else { return }
                switch update.kind {
                case .ready:
                    completion(.success(()))

                case .cancelled:
                    completion(.failure(Error.cancelled))

                case .failed(let error):
                    completion(.failure(error))

                case .progress:
                    break
                }
            }
            .disposed(by: disposeBag)

        downloadIfNeeded(attachment: attachment, parentKey: parentKey)
    }

    private func extract(zipFile: File, toFile file: File, download: Download) {
        unzipQueue.async { [weak self] in
            guard let self else { return }
            do {
                // Check whether zip file exists
                if !fileStorage.has(zipFile) {
                    // Check whether file exists
                    if !fileStorage.has(file) {
                        throw AttachmentDownloader.Error.cantUnzipSnapshot
                    }

                    // Try removing zip file, don't return error if it fails, we've got what we wanted.
                    try? fileStorage.remove(zipFile)
                    finishExtraction(downloader: self)
                    return
                }
                // Remove other contents of folder so that zip extraction doesn't fail
                removeDerivedSidecars(for: file.createUrl(), using: fileStorage.fileManager)
                let files: [File] = try fileStorage.contentsOfDirectory(at: zipFile.directory)
                for file in files {
                    guard file.name != zipFile.name || file.ext != zipFile.ext else { continue }
                    try? fileStorage.remove(file)
                }
                let progress = Progress(totalUnitCount: 100)
                let observer = progress.observe(\.fractionCompleted) { [weak self] progress, _ in
                    guard let self else { return }
                    let completedCount = progress.completedUnitCount
                    accessQueue.sync { [weak self] in
                        self?.extractions[download]?.progress.completedUnitCount = completedCount
                    }
                    observable.on(.next(Update(download: download, kind: .progress)))
                }
                accessQueue.sync(flags: .barrier) { [weak self] in
                    self?.extractions[download] = Extraction(progress: progress, observer: observer)
                }
                // Send first progress update
                observable.on(.next(Update(download: download, kind: .progress)))
                // Unzip to same directory
                try FileManager.default.unzipItem(at: zipFile.createUrl(), to: zipFile.createRelativeUrl(), progress: progress)
                // Try removing zip file, don't return error if it fails, we've got what we wanted.
                try? fileStorage.remove(zipFile)
                // Rename unzipped file if zip contained only 1 file and the names don't match
                let unzippedFiles: [File] = try fileStorage.contentsOfDirectory(at: file.directory)
                if unzippedFiles.count == 1, let unzipped = unzippedFiles.first, (unzipped.name != file.name) || (unzipped.ext != file.ext) {
                    try? fileStorage.move(from: unzipped, to: file)
                }
                // Check whether file exists
                if !fileStorage.has(file) {
                    throw AttachmentDownloader.Error.zipDidntContainRequestedFile
                }
                finishExtraction(downloader: self)
            } catch let error {
                DDLogError("AttachmentDownloader: unzip error - \(error)")
                if let error = error as? AttachmentDownloader.Error {
                    report(error: error, downloader: self)
                } else {
                    report(error: AttachmentDownloader.Error.cantUnzipSnapshot, downloader: self)
                }
            }
        }

        func finishExtraction(downloader: AttachmentDownloader) {
            self.dbQueue.async { [weak downloader] in
                guard let downloader else { return }
                do {
                    let request = MarkFileAsDownloadedDbRequest(key: download.key, libraryId: download.libraryId, downloaded: true, compressed: false)
                    try downloader.dbStorage.perform(request: request, on: downloader.dbQueue)
                    downloader.accessQueue.async(flags: .barrier) { [weak downloader] in
                        guard let downloader else { return }
                        downloader.extractions[download] = nil
                        downloader.observable.on(.next(Update(download: download, kind: .ready(compressed: false))))
                    }
                } catch let error {
                    DDLogError("AttachmentDownloader: can't store new compressed value - \(error)")
                    report(error: AttachmentDownloader.Error.cantUnzipSnapshot, downloader: downloader)
                }
            }
        }

        func report(error: Error, downloader: AttachmentDownloader) {
            downloader.accessQueue.async(flags: .barrier) { [weak downloader] in
                guard let downloader else { return }
                downloader.errors[download] = error
                downloader.extractions[download] = nil
                downloader.observable.on(.next(Update(download: download, kind: .failed(error))))
            }
        }
    }

    func cancel(key: String, parentKey: String?, libraryId: LibraryIdentifier) {
        let download = Download(key: key, parentKey: parentKey, libraryId: libraryId)
        cancel(downloads: [download])

        dbQueue.async { [weak self] in
            guard let self else { return }
            do {
                try dbStorage.perform(request: DeleteDownloadDbRequest(key: key, libraryId: libraryId), on: dbQueue)
            } catch let error {
                DDLogError("AttachmentDownloader: can't delete download \(key); \(String(describing: parentKey)); \(libraryId) - \(error)")
            }
        }
    }

    private func cancel(downloads: Set<Download>) {
        var tasks: [URLSessionTask] = []
        var backgroundTaskIds: Set<Int> = []

        accessQueue.sync(flags: .barrier) { [weak self] in
            guard let self else { return }
            for download in downloads {
                if let activeDownload = activeDownloads[download] {
                    activeDownloads[download] = nil
                    taskKeyToDownload[activeDownload.taskKey] = nil
                    extractions[download] = nil
                    if let task = activeDownload.task {
                        tasks.append(task)
                    } else {
                        backgroundTaskIds.insert(activeDownload.taskKey.id)
                    }
                } else if let index = queue.firstIndex(where: { $0.download == download }) {
                    queue.remove(at: index)
                } else {
                    continue
                }
                errors[download] = nil
                batchProgress?.totalUnitCount -= 100
                totalCount -= 1
            }
            resetBatchDataIfNeeded()
            startNextDownloadIfPossible()
            updateContinuedTask()
        }

        tasks.forEach({ $0.cancel() })
        if !backgroundTaskIds.isEmpty {
            session?.getAllTasks { tasks in
                for task in tasks where backgroundTaskIds.contains(task.taskIdentifier) {
                    task.cancel()
                }
            }
        }

        for download in downloads {
            observable.on(.next(Update(download: download, kind: .cancelled)))
        }
    }

    func cancelAll(invalidateSession: Bool = false) {
        DDLogInfo("AttachmentDownloader: stop all tasks")

        accessQueue.sync(flags: .barrier) { [weak self] in
            guard let self else { return }

            for download in activeDownloads.keys + queue.map({ $0.download }) {
                observable.on(.next(Update(download: download, kind: .cancelled)))
            }

            queue = []
            activeDownloads = [:]
            taskKeyToDownload = [:]
            extractions = [:]
            errors = [:]
            batchProgress = nil
            totalCount = 0
            updateContinuedTask()
        }

        for session in Set([session, foregroundSession].compactMap({ $0 })) {
            session.getAllTasks { tasks in
                for task in tasks {
                    task.cancel()
                }
            }
        }

        dbQueue.async { [weak self] in
            guard let self else { return }
            do {
                try dbStorage.perform(request: DeleteAllDownloadsDbRequest(), on: dbQueue)
            } catch let error {
                DDLogError("AttachmentDownloader: can't delete all downloads - \(error)")
            }
        }

        if invalidateSession {
            session?.invalidateAndCancel()
            foregroundSession?.invalidateAndCancel()
        }
    }

    func data(for key: String, parentKey: String?, libraryId: LibraryIdentifier) -> (progress: CGFloat?, error: Swift.Error?) {
        return accessQueue.sync { [weak self] in
            guard let self else { return (nil, nil) }
            let download = Download(key: key, parentKey: parentKey, libraryId: libraryId)
            let error = errors[download]
            if let activeDownload = activeDownloads[download] {
                let progress = CGFloat(activeDownload.progress.fractionCompleted)
                return (progress, error)
            } else if let extraction = extractions[download] {
                let progress = CGFloat(extraction.progress.fractionCompleted)
                return (progress, nil)
            } else if queue.contains(where: { $0.download.key == key && $0.download.libraryId == libraryId }) {
                return (0, error)
            } else {
                return (nil, error)
            }
        }
    }

    private func resetBatchDataIfNeeded() {
        guard activeDownloads.isEmpty && queue.isEmpty else { return }
        batchProgress = nil
        totalCount = 0
    }

    // MARK: - Foreground / background session

    /// Downloads are created in the in-process session whenever the app is running, either in foreground or in background with a continued processing task.
    /// Otherwise the background session is used, so that downloads continue while the app is suspended.
    private var shouldUseForegroundSession: Bool {
        #if TESTING
        return true
        #elseif MAINAPP
        return !isAppInBackground || continuedTask != nil
        #else
        // Share extension can be dismissed at any time, keep downloads in the background session.
        return false
        #endif
    }

    private func taskKey(for task: URLSessionTask, in session: URLSession) -> TaskKey {
        return TaskKey(id: task.taskIdentifier, inForeground: session === foregroundSession)
    }

    private var hasPendingDownloads: Bool {
        return !activeDownloads.isEmpty || !queue.isEmpty || pendingRetryCount > 0
    }

    private func appDidEnterBackground() {
        accessQueue.sync(flags: .barrier) { [weak self] in
            guard let self else { return }
            isAppInBackground = true
            // If the continued processing task is running, the app is not suspended and downloads can stay in the foreground session.
            guard continuedTask == nil else { return }
            moveForegroundDownloadsToBackgroundSession()
        }
    }

    private func appWillEnterForeground() {
        accessQueue.async(flags: .barrier) { [weak self] in
            guard let self else { return }
            isAppInBackground = false
            continuedTaskUnavailable = false
        }
    }

    /// The app is about to be suspended, which would stall downloads of the foreground session. Restart them in the background session.
    /// Needs to be called on `accessQueue` with barrier, when `shouldUseForegroundSession` is `false`.
    private func moveForegroundDownloadsToBackgroundSession() {
        let downloadsToMove = activeDownloads.filter({ $0.value.taskKey.inForeground })
        guard !downloadsToMove.isEmpty else { return }

        DDLogInfo("AttachmentDownloader: move \(downloadsToMove.count) downloads to background session")

        for (download, activeDownload) in downloadsToMove {
            activeDownload.task?.cancel()
            activeDownloads[download] = nil
            taskKeyToDownload[activeDownload.taskKey] = nil
            activeDownload.progress.completedUnitCount = 0
            let tuple = createDownloadTask(
                for: download,
                file: activeDownload.file,
                progress: activeDownload.progress,
                extractAfterDownload: activeDownload.extractAfterDownload,
                retryIfNeeded: activeDownload.retryIfNeeded,
                attempt: activeDownload.attempt
            )
            startDownloadTask(for: download, downloadTaskTuple: tuple)
        }
    }

    // MARK: - Continued processing task

    /// Asks the system (iOS 26+) to keep the app running if it's backgrounded while downloads are in progress. The system shows progress in a Live Activity.
    /// The request has to be submitted while the app is in foreground. Needs to be called on `accessQueue` with barrier.
    ///
    /// The system shows the Live Activity as soon as the task starts, also while the app is in foreground. A single file, like an attachment which
    /// is downloaded to be opened, is usually there in a moment, so the task is requested for it only when the download takes long.
    private func requestContinuedTaskIfNeeded(afterDelay: Bool = false) {
        #if MAINAPP && !TESTING
        guard #available(iOS 26.0, *) else { return }
        guard continuedTask == nil, !continuedTaskRequested, !continuedTaskUnavailable, !isAppInBackground, hasPendingDownloads, let bundleId = Bundle.main.bundleIdentifier else { return }

        if !afterDelay && totalCount <= 1 {
            guard !continuedTaskDelayScheduled else { return }
            continuedTaskDelayScheduled = true
            accessQueue.asyncAfter(deadline: .now() + Self.continuedTaskSingleDownloadDelay, flags: .barrier) { [weak self] in
                guard let self else { return }
                continuedTaskDelayScheduled = false
                requestContinuedTaskIfNeeded(afterDelay: true)
            }
            return
        }

        continuedTaskRequested = true
        // Identifier has to match the wildcard in `BGTaskSchedulerPermittedIdentifiers` and each identifier can be registered only once.
        let identifier = "\(bundleId).downloads.\(UUID().uuidString)"
        let subtitle = continuedTaskSubtitle

        DispatchQueue.main.async { [weak self] in
            let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { [weak self] task in
                guard let self, let task = task as? BGContinuedProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                continuedTaskDidStart(task)
            }

            var submitted = false
            if registered {
                let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: L10n.Collections.downloadAttachments, subtitle: subtitle)
                // If the system can't run the task right away, downloads fall back to the background session when the app is backgrounded.
                request.strategy = .fail
                do {
                    try BGTaskScheduler.shared.submit(request)
                    submitted = true
                } catch let error {
                    DDLogWarn("AttachmentDownloader: can't submit continued processing task - \(error)")
                }
            } else {
                DDLogWarn("AttachmentDownloader: can't register continued processing task")
            }

            guard !submitted, let self else { return }
            accessQueue.async(flags: .barrier) { [weak self] in
                guard let self else { return }
                continuedTaskRequested = false
                // Don't retry for each download, try again when the app comes to foreground next time.
                continuedTaskUnavailable = true
            }
        }
        #endif
    }

    @available(iOS 26.0, *)
    private func continuedTaskDidStart(_ task: BGContinuedProcessingTask) {
        // Called when the system needs resources or when the user stops the task in the Live Activity. Remaining downloads are cancelled.
        task.expirationHandler = { [weak self, weak task] in
            guard let task else { return }
            if let self {
                continuedTaskDidExpire(task)
            }
            task.setTaskCompleted(success: false)
        }

        accessQueue.async(flags: .barrier) { [weak self] in
            guard let self else {
                task.setTaskCompleted(success: true)
                return
            }
            continuedTaskRequested = false
            guard hasPendingDownloads else {
                // Downloads finished before the task was started.
                task.setTaskCompleted(success: true)
                return
            }
            DDLogInfo("AttachmentDownloader: continued processing task started")
            continuedTask = task
            updateContinuedTask()
        }
    }

    @available(iOS 26.0, *)
    private func continuedTaskDidExpire(_ task: BGContinuedProcessingTask) {
        DDLogInfo("AttachmentDownloader: continued processing task expired")
        let shouldCancel = accessQueue.sync(flags: .barrier) { [weak self] () -> Bool in
            guard let self, continuedTask === task else { return false }
            continuedTask = nil
            return isAppInBackground
        }
        // The system doesn't tell whether the user stopped the task in the Live Activity or it ran out of resources. Stop button has to stop downloads,
        // so they are cancelled in both cases. In foreground there is no Live Activity and downloads just continue.
        guard shouldCancel else { return }
        cancelAll()
    }

    private var continuedTaskSubtitle: String {
        let remaining = queue.count + activeDownloads.count + pendingRetryCount
        return L10n.Items.toolbarDownloaded(max(0, totalCount - remaining), totalCount)
    }

    /// Updates progress shown by the system. Needs to be called on `accessQueue`.
    private func reportContinuedTaskProgress() {
        guard #available(iOS 26.0, *), let task = continuedTask as? BGContinuedProcessingTask, let batchProgress else { return }
        let total = max(1, batchProgress.totalUnitCount)
        task.progress.totalUnitCount = total
        task.progress.completedUnitCount = min(total, Int64(batchProgress.fractionCompleted * Double(total)))
    }

    /// Updates the Live Activity or finishes the task when there's nothing left to download. Needs to be called on `accessQueue` with barrier.
    private func updateContinuedTask() {
        guard #available(iOS 26.0, *), let task = continuedTask as? BGContinuedProcessingTask else { return }

        guard hasPendingDownloads else {
            DDLogInfo("AttachmentDownloader: continued processing task finished")
            continuedTask = nil
            task.progress.completedUnitCount = task.progress.totalUnitCount
            task.setTaskCompleted(success: true)
            return
        }

        reportContinuedTaskProgress()
        task.updateTitle(task.title, subtitle: continuedTaskSubtitle)
    }

    // MARK: - Helpers

    private func addProgressToBatchProgress(progress: Progress) {
        if let batchProgress {
            batchProgress.addChild(progress, withPendingUnitCount: progress.totalUnitCount)
            batchProgress.totalUnitCount += progress.totalUnitCount
        } else {
            let batchProgress = Progress(totalUnitCount: progress.totalUnitCount)
            batchProgress.addChild(progress, withPendingUnitCount: progress.totalUnitCount)
            self.batchProgress = batchProgress
        }
        totalCount += 1
    }

    private func createDownloadTask(for download: Download, file: File, progress: Progress, extractAfterDownload: Bool, retryIfNeeded: Bool, attempt: Int) -> (URLSessionTask, ActiveDownload)? {
        do {
            let request: URLRequest
            if case .custom = download.libraryId, webDavController.sessionStorage.isEnabled {
                guard let url = webDavController.currentUrl?.appendingPathComponent("\(download.key).zip") else { return nil }
                let apiRequest = FileRequest(webDavUrl: url, destination: file)
                request = try webDavController.createURLRequest(from: apiRequest)
            } else {
                let apiRequest = FileRequest(libraryId: download.libraryId, userId: userId, key: download.key, destination: file)
                request = try apiClient.urlRequest(from: apiRequest)
            }
            let inForeground = shouldUseForegroundSession
            let task = (inForeground ? foregroundSession : session)!.downloadTask(with: request)
            let taskKey = TaskKey(id: task.taskIdentifier, inForeground: inForeground)

            let sessionName = inForeground ? "foreground" : "background"
            DDLogInfo("AttachmentDownloader: create \(sessionName) download of \(download.key); (\(String(describing: download.parentKey))); \(download.libraryId) = \(task.taskIdentifier)")

            let activeDownload = ActiveDownload(
                taskKey: taskKey,
                task: task,
                file: file,
                progress: progress,
                extractAfterDownload: extractAfterDownload,
                retryIfNeeded: retryIfNeeded,
                logData: ApiLogger.log(urlRequest: request, encoding: .url, logParams: .headers),
                attempt: attempt
            )
            activeDownloads[download] = activeDownload
            taskKeyToDownload[taskKey] = download
            return (task, activeDownload)
        } catch let error {
            errors[download] = error
            observable.on(.next(.init(download: download, kind: .failed(error))))
            return nil
        }
    }

    private func createDownloadTask(from enqueuedDownload: EnqueuedDownload) -> (URLSessionTask, ActiveDownload)? {
        createDownloadTask(
            for: enqueuedDownload.download,
            file: enqueuedDownload.file,
            progress: enqueuedDownload.progress,
            extractAfterDownload: enqueuedDownload.extractAfterDownload,
            retryIfNeeded: enqueuedDownload.retryIfNeeded,
            attempt: 0
        )
    }

    private func createDownloadTask(from download: Download, retrying activeDownload: ActiveDownload) -> (URLSessionTask, ActiveDownload)? {
        createDownloadTask(
            for: download,
            file: activeDownload.file,
            progress: activeDownload.progress,
            extractAfterDownload: activeDownload.extractAfterDownload,
            retryIfNeeded: activeDownload.retryIfNeeded,
            attempt: activeDownload.attempt + 1
        )
    }

    private func startDownloadTask(for download: Download, downloadTaskTuple: (URLSessionTask, ActiveDownload)?) {
        if let (task, activeDownload) = downloadTaskTuple {
            // Update local download with task id. Only tasks of the background session survive the app, a foreground download is restarted from scratch on next launch.
            dbQueue.async { [weak self] in
                guard let self else { return }
                do {
                    let request = CreateEditDownloadDbRequest(
                        taskId: activeDownload.taskKey.inForeground ? nil : activeDownload.taskKey.id,
                        key: download.key,
                        parentKey: download.parentKey,
                        libraryId: download.libraryId
                    )
                    try dbStorage.perform(request: request, on: dbQueue)
                } catch let error {
                    DDLogError("AttachmentDownloader: can't store newly created task id - \(error)")
                }
            }
            // Start download
            task.resume()
            requestContinuedTaskIfNeeded()
            return
        }

        dbQueue.async { [weak self] in
            guard let self else { return }
            do {
                try dbStorage.perform(request: DeleteDownloadDbRequest(key: download.key, libraryId: download.libraryId), on: dbQueue)
            } catch let error {
                DDLogError("AttachmentDownloader: could not remove unsuccessful task creation from db - \(error)")
            }
        }
    }

    private func startNextDownloadIfPossible() {
        while activeDownloads.count < Self.maxConcurrentDownloads && !queue.isEmpty {
            let enqueuedDownload = queue.removeFirst()
            startDownloadTask(for: enqueuedDownload.download, downloadTaskTuple: createDownloadTask(from: enqueuedDownload))
        }
    }

    private func retryDownload(_ download: Download, after activeDownload: ActiveDownload) {
        pendingRetryCount = max(0, pendingRetryCount - 1)
        startDownloadTask(for: download, downloadTaskTuple: createDownloadTask(from: download, retrying: activeDownload))
    }

    private static let maxAttemptCount = 10

    private func finish(activeDownload: ActiveDownload, download: Download, compressed: Bool?, result: Result<Bool, Swift.Error>, retryDelay: RetryDelay?) {
        activeDownloads[download] = nil
        taskKeyToDownload[activeDownload.taskKey] = nil
        resetBatchDataIfNeeded()

        DDLogInfo("AttachmentDownloader: finished downloading \(activeDownload.taskKey.id); \(download.key); \(download.parentKey ?? "-"); \(download.libraryId)")

        switch result {
        case .success(let notifyObserver):
            deleteDownload()
            errors[download] = nil
            if notifyObserver {
                observable.on(.next(Update(download: download, kind: .ready(compressed: compressed))))
            }

        case .failure(let error):
            if (error as NSError).code == NSURLErrorCancelled {
                deleteDownload()
                errors[download] = nil
                batchProgress?.totalUnitCount -= 100
                if totalCount > 0 {
                    totalCount -= 1
                }
                observable.on(.next(Update(download: download, kind: .cancelled)))
            } else if let retryDelay, activeDownload.attempt + 1 < Self.maxAttemptCount {
                // File should be removed by caller, no need to remove it here.
                let nextAttempt = activeDownload.attempt + 1
                pendingRetryCount += 1
                DDLogInfo("AttachmentDownloader: retrying download of \(download.key); \(download.parentKey ?? "-"); \(download.libraryId)")
                accessQueue.asyncAfter(deadline: .now() + retryDelay.seconds(for: nextAttempt), flags: .barrier) { [weak self] in
                    self?.retryDownload(download, after: activeDownload)
                }
                return
            } else if shouldUseExistingFileOnFailure(error, activeDownload: activeDownload) {
                DDLogError("AttachmentDownloader: failed to download remotely changed attachment \(activeDownload.taskKey.id) - \(error)")
                // The download is over, otherwise it would be restored on each launch and fail again (e.g. file missing on the server).
                deleteDownload()
                errors[download] = nil
                observable.on(.next(Update(download: download, kind: .ready(compressed: compressed))))
            } else {
                DDLogError("AttachmentDownloader: failed to download attachment \(activeDownload.taskKey.id) - \(error)")
                // The download is over, otherwise it would be restored on each launch and fail again (e.g. file missing on the server).
                // The user can retry by opening the attachment.
                deleteDownload()
                errors[download] = error
                observable.on(.next(Update(download: download, kind: .failed(error))))
            }
        }

        // If observer notification is enabled, file is not being extracted and we can start downloading next file in queue
        startNextDownloadIfPossible()
        updateContinuedTask()

        func deleteDownload() {
            dbQueue.sync { [weak self] in
                guard let self else { return }
                do {
                    try dbStorage.perform(request: DeleteDownloadDbRequest(key: download.key, libraryId: download.libraryId), on: dbQueue)
                } catch let error {
                    DDLogError("AttachmentDownloader: could not remove download from db - \(error)")
                }
            }
        }

        func shouldUseExistingFileOnFailure(_ error: Swift.Error, activeDownload: ActiveDownload) -> Bool {
            guard fileStorage.has(activeDownload.file) else { return false }
            return (error as? AttachmentDownloader.Error) != .invalidZipDownload
        }
    }

    private func logResponse(for startData: ApiLogger.StartData, task: URLSessionTask, error: Swift.Error?) {
        let statusCode = (task.response as? HTTPURLResponse)?.statusCode ?? -1
        let headers = (task.response as? HTTPURLResponse)?.headers.dictionary
        if let error {
            ApiLogger.logFailedresponse(error: error, headers: headers, statusCode: statusCode, startData: startData)
        } else {
            ApiLogger.logSuccessfulResponse(statusCode: statusCode, data: nil, headers: headers, startData: startData)
        }
    }
}

extension AttachmentDownloader: URLSessionDownloadDelegate {
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let statusCode = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? -1
        var download: Download?
        var activeDownload: ActiveDownload?
        accessQueue.sync { [weak self] in
            guard let self else { return }
            download = taskKeyToDownload[taskKey(for: downloadTask, in: session)]
            activeDownload = download.flatMap({ self.activeDownloads[$0] })
        }
        guard let download, let activeDownload else {
            DDLogError("AttachmentDownloader: didFinishDownloadingTo \(downloadTask.taskIdentifier) finished but currentDownload is nil")
            return
        }

        let downloadedFile = Files.file(from: location)
        let error: Swift.Error?
        var retryDelay: RetryDelay?
        switch statusCode {
        case 401:
            error = createError(from: downloadTask, statusCode: 401, response: "Unauthorized")

        case 403:
            error = createError(from: downloadTask, statusCode: 403, response: "Forbidden")

        case 404:
            error = createError(from: downloadTask, statusCode: 404, response: "Not Found")

        case 410:
            error = createError(from: downloadTask, statusCode: 410, response: "Gone")
            // The signed files.zotero.net URL, which the API `/file` request redirects to, can expire before it's used (e.g. when the background session retries it
            // after a dropped connection). Retrying the task would hit the expired URL again, so retry the original `/file` request to get a freshly signed URL.
            if activeDownload.retryIfNeeded, downloadTask.currentRequest?.url?.host == Self.signedFileHost {
                retryDelay = .progressive()
            }

        case 429:
            error = createError(from: downloadTask, statusCode: 429, response: "Too Many Requests")
            if activeDownload.retryIfNeeded {
                retryDelay = retryAfterDelay(for: downloadTask)
            }

        case 500..<600 where statusCode != 507:
            // Retry server errors like other API requests do. Ignore 507, if WebDAV server is full, retrying won't help.
            error = createError(from: downloadTask, statusCode: statusCode, response: HTTPURLResponse.localizedString(forStatusCode: statusCode))
            if activeDownload.retryIfNeeded {
                retryDelay = retryAfterDelay(for: downloadTask)
            }

        case 200..<300:
            error = checkFileResponse(for: downloadedFile, fileStorage: fileStorage, downloadTask: downloadTask)

        default:
            // Any other non-2xx response is a failure, otherwise the response body would be stored as the attachment file.
            error = createError(from: downloadTask, statusCode: statusCode, response: HTTPURLResponse.localizedString(forStatusCode: statusCode))
        }
        if let data = activeDownload.logData {
            logResponse(for: data, task: downloadTask, error: error)
        }
        DDLogInfo("AttachmentDownloader: didFinishDownloadingTo \(downloadTask.taskIdentifier)")

        if let error {
            try? fileStorage.remove(downloadedFile)
            accessQueue.sync(flags: .barrier) { [weak self] in
                self?.finish(activeDownload: activeDownload, download: download, compressed: nil, result: .failure(error), retryDelay: retryDelay)
            }
            return
        }

        var zipFile: File?
        var shouldExtractAfterDownload = activeDownload.extractAfterDownload
        var isCompressed = webDavController.sessionStorage.isEnabled && !download.libraryId.isGroupLibrary
        if let response = downloadTask.response as? HTTPURLResponse {
            let _isCompressed = response.value(forHTTPHeaderField: "Content-Type") == "application/zip"
            isCompressed = isCompressed || _isCompressed
        }
        if isCompressed {
            if !fileStorage.isZip(file: downloadedFile) {
                try? fileStorage.remove(downloadedFile)
                accessQueue.sync(flags: .barrier) { [weak self] in
                    self?.finish(activeDownload: activeDownload, download: download, compressed: nil, result: .failure(AttachmentDownloader.Error.invalidZipDownload), retryDelay: nil)
                }
                return
            }
            zipFile = activeDownload.file.copy(withExt: "zip")
        } else {
            shouldExtractAfterDownload = false
        }

        do {
            // If there is some older version of given file, remove so that it can be replaced
            removeDerivedSidecars(for: activeDownload.file.createUrl(), using: fileStorage.fileManager)
            if let zipFile, fileStorage.has(zipFile) {
                try fileStorage.remove(zipFile)
            }
            if fileStorage.has(activeDownload.file) {
                try fileStorage.remove(activeDownload.file)
            }
            // Move downloaded file to new location
            try fileStorage.move(from: location.path, to: zipFile ?? activeDownload.file)

            dbQueue.sync { [weak self] in
                guard let self else { return }
                // Mark file as downloaded in DB
                let request = MarkFileAsDownloadedDbRequest(key: download.key, libraryId: download.libraryId, downloaded: true, compressed: isCompressed)
                try? dbStorage.perform(request: request, on: dbQueue)
            }

            accessQueue.sync(flags: .barrier) { [weak self] in
                self?.finish(activeDownload: activeDownload, download: download, compressed: isCompressed, result: .success(!shouldExtractAfterDownload), retryDelay: nil)
            }

            if let zipFile, shouldExtractAfterDownload {
                extract(zipFile: zipFile, toFile: activeDownload.file, download: download)
            }
        } catch let error {
            accessQueue.sync(flags: .barrier) { [weak self] in
                self?.finish(activeDownload: activeDownload, download: download, compressed: isCompressed, result: .failure(error), retryDelay: nil)
            }
        }

        func retryAfterDelay(for downloadTask: URLSessionDownloadTask) -> RetryDelay {
            let retryAfter = (downloadTask.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After")
            if let interval = RetryDelay.retryAfterInterval(from: retryAfter) {
                return .constant(interval)
            }
            return .progressive()
        }

        func checkFileResponse(for file: File, fileStorage: FileStorage, downloadTask: URLSessionDownloadTask) -> Swift.Error? {
            if fileStorage.isEmptyOrNotFoundResponse(file: file) {
                return createError(from: downloadTask, statusCode: 404, response: "Not Found")
            }
            return nil
        }

        func createError(from downloadTask: URLSessionDownloadTask, statusCode: Int, response: String) -> AFResponseError {
            return AFResponseError(
                url: downloadTask.currentRequest?.url,
                httpMethod: downloadTask.currentRequest?.httpMethod ?? "Unknown",
                error: .responseValidationFailed(reason: .unacceptableStatusCode(code: statusCode)),
                headers: (downloadTask.response as? HTTPURLResponse)?.allHeaderFields,
                response: response
            )
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        var download: Download?
        var activeDownload: ActiveDownload?
        accessQueue.sync { [weak self] in
            guard let self else { return }
            download = taskKeyToDownload[taskKey(for: downloadTask, in: session)]
            activeDownload = download.flatMap({ self.activeDownloads[$0] })
        }
        guard let download, let activeDownload else { return }
        // Size is unknown (-1) when the server doesn't send Content-Length.
        if totalBytesExpectedToWrite > 0 {
            activeDownload.progress.completedUnitCount = min(100, Int64(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) * 100))
        }
        accessQueue.sync { [weak self] in
            self?.reportContinuedTaskProgress()
        }
        observable.on(.next(Update(download: download, kind: .progress)))
    }
}

extension AttachmentDownloader: URLSessionDelegate {
    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DDLogInfo("AttachmentDownloader: urlSessionDidFinishEvents for background session")
        inMainThread { [weak self] in
            self?.backgroundCompletionHandler?()
            self?.backgroundCompletionHandler = nil
        }
    }
}

extension AttachmentDownloader: URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let sessionStorage = webDavController.sessionStorage
        let protectionSpace = challenge.protectionSpace
        guard sessionStorage.isEnabled,
              sessionStorage.isVerified,
              protectionSpace.authenticationMethod == NSURLAuthenticationMethodHTTPBasic || protectionSpace.authenticationMethod == NSURLAuthenticationMethodHTTPDigest,
              protectionSpace.host == sessionStorage.host,
              protectionSpace.port == sessionStorage.port,
              protectionSpace.protocol == sessionStorage.scheme.rawValue
        else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(user: sessionStorage.username, password: sessionStorage.password, persistence: .permanent))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Swift.Error?) {
        accessQueue.sync(flags: .barrier) { [weak self] in
            guard let self, let error else { return }
            let taskKey = taskKey(for: task, in: session)
            if let download = taskKeyToDownload[taskKey], let activeDownload = activeDownloads[download] {
                if let data = activeDownload.logData {
                    logResponse(for: data, task: task, error: error)
                }
                finish(activeDownload: activeDownload, download: download, compressed: nil, result: .failure(error), retryDelay: nil)
            } else if !taskKey.inForeground && activeDownloads.isEmpty {
                // Though in some cases the `URLSession` can report errors before `activeDownloads` is populated with data (when app was killed manually for example), so let's just store errors
                // so that it's apparent that these tasks finished already.
                initialErrors[task.taskIdentifier] = error
            }
        }
    }
}
