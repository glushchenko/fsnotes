//
//  ViewController.swift
//  FSNotes
//
//  Created by Oleksandr Glushchenko on 7/20/17.
//  Copyright © 2017 Oleksandr Glushchenko. All rights reserved.
//

import Cocoa
import Carbon.HIToolbox
import Foundation
import Shout
import UserNotifications
import WebKit

class ViewController: EditorViewController,
    NSSplitViewDelegate,
    NSOutlineViewDelegate,
    NSOutlineViewDataSource,
    NSTextFieldDelegate,
    UNUserNotificationCenterDelegate {
    
    // MARK: - Properties
    public var fsManager: FileSystemEventManager?
    public var projectSettingsViewController: ProjectSettingsViewController?

    private var isPreLoaded = false
    
    let storage = Storage.shared()
    
    private var sidebarTimer = Timer()
    private var selectRowTimer = Timer()

    private var isEditorStateLocked = false
    private var restoreEditorFocusAfterWake = false

    private let searchQueue = OperationQueue()
    private let counterQueue = OperationQueue()
    private var lastRenderedSortBy: SortBy?

    public static var gitQueue = OperationQueue()
    public static var gitQueueBusy: Bool = false
    public static var gitQueueOperationDate: Date?

    public var prevCommit: Commit?

    /* Git */
    private var updateViews = [Note]()

    var tagsScannerQueue = [Note]()

    @available(*, deprecated, message: "Remove after macOS 10.15 is no longer supported")
    public var printerLegacy: PrinterLegacy?

    override var representedObject: Any? {
        didSet { }  // Update the view, if already loaded.
    }

    // MARK: - IBOutlets
    @IBOutlet weak var nonSelectedLabel: NSTextField!

    @IBOutlet weak var splitView: EditorSplitView!
    @IBOutlet var editor: EditTextView!
    @IBOutlet weak var editAreaScroll: EditorScrollView!
    @IBOutlet weak var search: SearchTextField!
    @IBOutlet weak var notesTableView: NotesTableView!
    @IBOutlet var noteMenu: NSMenu!
    @IBOutlet weak var sidebarOutlineView: SidebarOutlineView!
    @IBOutlet weak var sidebarSplitView: NSSplitView!
    @IBOutlet weak var notesListCustomView: NSView!
    @IBOutlet weak var outlineHeader: OutlineHeaderView!
    @IBOutlet weak var showInSidebar: NSMenuItem!
    @IBOutlet weak var searchTopConstraint: NSLayoutConstraint!
    @IBOutlet weak var searchBottomConstraint: NSLayoutConstraint!

    @IBOutlet weak var lockedFolder: NSTextField!
    @IBOutlet weak var newNoteButton: NSButton!
    @IBOutlet weak var titleLabel: TitleTextField! {
        didSet {
            let clickGesture = NSClickGestureRecognizer()
            clickGesture.target = self
            clickGesture.numberOfClicksRequired = 2
            clickGesture.buttonMask = 0x1
            clickGesture.action = #selector(switchTitleToEditMode)
            
            titleLabel.addGestureRecognizer(clickGesture)
        }
    }
    @IBOutlet weak var shareButton: NSButton!
    @IBOutlet weak var sortByOutlet: NSMenuItem!

    @IBOutlet weak var titleBarAdditionalView: NSVisualEffectView! {
        didSet {
            let layer = CALayer()
            layer.frame = titleBarAdditionalView.bounds
            layer.backgroundColor = .clear
            titleBarAdditionalView.wantsLayer = true
            titleBarAdditionalView.layer = layer
            titleBarAdditionalView.alphaValue = 0
        }
    }
    @IBOutlet weak var previewButton: NSButton! {
        didSet {
            previewButton.state = vcEditor?.isPreviewEnabled() == true ? .on : .off
        }
    }
    @IBOutlet weak var titleBarView: TitleBarView! {
        didSet {
            titleBarView.onMouseExitedClosure = { [weak self] in
                DispatchQueue.main.async {
                    NSAnimationContext.runAnimationGroup({ context in
                        context.duration = 0.35
                        self?.titleBarAdditionalView.alphaValue = 0
                        self?.titleLabel.backgroundColor = .clear
                    }, completionHandler: nil)
                }
            }
            titleBarView.onMouseEnteredClosure = { [weak self] in
                DispatchQueue.main.async {
                    guard self?.titleLabel.isEnabled == false || self?.titleLabel.isEditable == false else { return }
                    
                    if let note = self?.editor.note {
                        if note.isEncryptedAndLocked() {
                            self?.lockUnlock.image = NSImage(named: NSImage.lockLockedTemplateName)
                        } else {
                            self?.lockUnlock.image = NSImage(named: NSImage.lockUnlockedTemplateName)
                        }
                    }

                    self?.lockUnlock.isHidden = (self?.editor.note == nil)
                    self?.editorLockSeparator?.isHidden = (self?.editor.note == nil)

                    NSAnimationContext.runAnimationGroup({ context in
                        context.duration = 0.35
                        self?.titleBarAdditionalView.alphaValue = 1
                    }, completionHandler: nil)
                }
            }
        }
    }

    @IBOutlet weak var lockUnlock: NSButton!
    private var editorLockSeparator: NSBox?

    @IBOutlet weak var sidebarScrollView: NSScrollView!
    @IBOutlet weak var notesScrollView: NSScrollView!

    @IBOutlet weak var menuChangeCreationDate: NSMenuItem!
    
    @IBOutlet weak var counter: NSTextField!
    @IBOutlet weak var editorCounterViewHeight: NSLayoutConstraint!
    @IBOutlet weak var editorCounterTopSpacing: NSLayoutConstraint!
    @IBOutlet weak var notesCounterViewHeight: NSLayoutConstraint!
    @IBOutlet weak var notesCounter: NSTextField!
    
    // MARK: - Overrides
    
    override func viewDidLoad() {
        if isPreLoaded {
            return
        }

        isPreLoaded = true

        if #available(macOS 26.0, *) {
            newNoteButton.bezelStyle = .glass
            newNoteButton.borderShape = .circle
            newNoteButton.controlSize = .large
            newNoteButton.isBordered = true
        } else {
            newNoteButton.bezelStyle = .texturedRounded
            newNoteButton.controlSize = .regular
            newNoteButton.isBordered = false
            newNoteButton.contentTintColor = .labelColor
            for constraint in newNoteButton.constraints where constraint.secondItem == nil
                && (constraint.firstAttribute == .width || constraint.firstAttribute == .height) {
                constraint.constant = 28
            }
        }
        newNoteButton.imagePosition = .imageOnly

        configureEditorActionsGroup()

        if #available(macOS 11.0, *) {
            let image = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: nil)
            let config = NSImage.SymbolConfiguration(pointSize: 16, weight: .regular)
            newNoteButton.image = image?.withSymbolConfiguration(config)
        } else {
            newNoteButton.image = NSImage(named: NSImage.touchBarComposeTemplateName)
        }

        configureShortcuts()
        configureDelegates()
        configureLayout()
        configureEditor()

        // Must before event manager starts
        self.storage.checkWelcome()
        
        fsManager = FileSystemEventManager(storage: storage, delegate: self)
        fsManager?.start()

        loadBookmarks(data: UserDefaultsManagement.sftpAccessData)
        loadBookmarks(data: UserDefaultsManagement.gitPrivateKeyData)

        loadMoveMenu()
        loadSortBySetting()
        checkSidebarConstraint()

    #if CLOUD_RELATED_BLOCK
        registerKeyValueObserver()
    #endif

        ViewController.gitQueue.maxConcurrentOperationCount = 1

        notesTableView.doubleAction = #selector(self.doubleClickOnNotesTable)

        DispatchQueue.global().async {
            self.storage.loadInboxAndTrash()

            DispatchQueue.main.async {
                self.buildSearchQuery()
                self.configureSidebar()
                self.configureNoteList()
                self.observeSharedInbox()
            }
        }
    }
    
    private func observeSharedInbox() {
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(importSharedClips), name: SharedInbox.didEnqueue, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(importSharedClips), name: NSApplication.didBecomeActiveNotification, object: nil
        )
        importSharedClips()
    }

    @objc private func importSharedClips() {
        guard let inbox = storage.getDefault(), !inbox.isEncrypted,
              let queue = try? SharedInbox.directory() else { return }

        let files = FileManager.default
        guard let clips = try? files.contentsOfDirectory(at: queue, includingPropertiesForKeys: nil,
                                                         options: .skipsHiddenFiles) else { return }
        for clip in clips where SharedInbox.fileExtensions.contains(clip.pathExtension) {
            let title = SharedInbox.noteTitle(from: clip)
            do {
                if clip.pathExtension == "fsclip" {
                    let note = Note(name: title, project: inbox, type: .Markdown, cont: .textBundleV2)
                    do {
                        var links: [String] = []
                        let folders = try files.contentsOfDirectory(at: clip, includingPropertiesForKeys: nil)
                            .sorted { (Int($0.lastPathComponent) ?? 0) < (Int($1.lastPathComponent) ?? 0) }
                        for folder in folders {
                            for attachment in try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                                let data = try Data(contentsOf: attachment)
                                guard let (path, _) = note.save(data: data, preferredName: attachment.lastPathComponent) else {
                                    throw CocoaError(.fileWriteUnknown)
                                }
                                let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "()[]"))
                                let label = attachment.lastPathComponent.addingPercentEncoding(withAllowedCharacters: allowed) ?? attachment.lastPathComponent
                                let escapedPath = path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path
                                links.append("![\(label)](\(escapedPath))")
                            }
                        }
                        note.content = NSMutableAttributedString(string: title + "\n\n" + links.joined(separator: "\n\n") + "\n")
                        guard note.saveSimple() else { throw CocoaError(.fileWriteUnknown) }
                    } catch {
                        try? files.removeItem(at: note.url)
                        throw error
                    }
                    try files.removeItem(at: clip)
                    continue
                }
                let ext = clip.pathExtension
                let data = try Data(contentsOf: clip)
                var number = 1
                while true {
                    let name = number == 1 ? title : "\(title) \(number)"
                    let destination = inbox.url.appendingPathComponent(name).appendingPathExtension(ext)
                    if !files.fileExists(atPath: destination.path) {
                        try data.write(to: destination, options: .atomic)
                        break
                    }
                    // Identical content also covers a retry after writing the note.
                    if (try? Data(contentsOf: destination)) == data { break }
                    number += 1
                }
                try files.removeItem(at: clip)
            } catch {
                NSLog("Could not import shared page: %@", error.localizedDescription)
            }
        }
    }

    override func viewDidAppear() {
        
        // Init window size
        if UserDefaultsManagement.isFirstLaunch {
            if let window = self.view.window {
                let newSize = NSSize(width: 1200, height: window.frame.height)
                window.setContentSize(newSize)
                window.center()
            }
            
            self.sidebarSplitView.setPosition(200, ofDividerAt: 0)
            self.splitView.setPosition(300, ofDividerAt: 0)
            
            UserDefaultsManagement.sidebarTableWidth = 200
            UserDefaultsManagement.notesTableWidth = 300
            
            UserDefaultsManagement.isFirstLaunch = false
        }
        
        // Restore window position
        if let x = UserDefaultsManagement.lastScreenX,
            let y = UserDefaultsManagement.lastScreenY {
            view.window?.setFrameOrigin(NSPoint(x: x, y: y))

            UserDefaultsManagement.lastScreenX = nil
            UserDefaultsManagement.lastScreenY = nil
        }

        if UserDefaultsManagement.fullScreen {
            view.window?.toggleFullScreen(nil)
        }
    }

    public func preLoadProjectsData() {
        let projectsLoading = Date()
        let results = self.storage.getProjectDiffs()

        OperationQueue.main.addOperation {
            self.sidebarOutlineView.removeRows(projects: results.0)
            self.sidebarOutlineView.insertRows(projects: results.1)
            self.notesTableView.doVisualChanges(results: (results.2, results.3, []))
        }

        print("0. Projects diff loading finished in \(projectsLoading.timeIntervalSinceNow * -1) seconds")

        let diffLoading = Date()
        for project in self.storage.getProjects() {
            let changes = project.checkNotesCacheDiff()
            self.notesTableView.doVisualChanges(results: changes)
        }

        // Reload added projects
        self.fsManager?.restart()
        
        self.storage.migrationAPIIds()

        print("1. Notes diff loading finished in \(diffLoading.timeIntervalSinceNow * -1) seconds")

        let tagsPoint = Date()

        // Schedule git actions
        self.scheduleSnapshots()
        self.schedulePull()

        // Loads tags
        self.storage.loadNotesContent()

        DispatchQueue.main.async {
            if self.storage.isCrashedLastTime && !UserDefaultsManagement.showWelcome {

                // Unsafe – resets selected note
                self.restoreSidebar()
            }
            
            UserDefaultsManagement.showWelcome = false
            
            // Safe – only tags loading
            self.sidebarOutlineView.loadAllTags()
        }

        print("2. Tags loading finished in \(tagsPoint.timeIntervalSinceNow * -1) seconds")

        let highlightCachePoint = Date()
        for note in self.storage.noteList {
            note.cache()
        }
        
        print("3. Notes attributes cache for \(self.storage.noteList.count) notes in \(highlightCachePoint.timeIntervalSinceNow * -1) seconds")

        let gitCachePoint = Date()
        self.cacheGitRepositories()
        print("4. git history cached in \(gitCachePoint.timeIntervalSinceNow * -1) seconds")

    }
    
    // MARK: - Initial configuration
    
    private func configureLayout() {
        searchTopConstraint.constant = search.headerVerticalPadding
        searchBottomConstraint.constant = search.headerVerticalPadding

        if #available(macOS 26.0, *) {
            // Keep the taller header layout for Liquid Glass.
        } else {
            for constraint in outlineHeader.constraints where constraint.firstAttribute == .height
                && constraint.secondItem == nil {
                constraint.constant = 40
            }
            for constraint in titleBarView.constraints where constraint.firstAttribute == .height
                && constraint.secondItem == nil {
                constraint.constant = 38
            }
            sidebarScrollView.contentView.contentInsets.top = 38
            sidebarScrollView.scrollerInsets.top = 38
        }
        
        dropTitle()

        editor.configure()
        notesTableView.setDraggingSourceOperationMask(.every, forLocal: false)
                
        if (UserDefaultsManagement.horizontalOrientation) {
            self.splitView.isVertical = false
        }

        updateCounterVisibility()

        self.menuChangeCreationDate.title = NSLocalizedString("Change Creation Date", comment: "Menu")

        self.shareButton.sendAction(on: .leftMouseDown)
        self.setTableRowHeight()

        self.sidebarOutlineView.sidebarItems = Sidebar().getList()
        self.sidebarOutlineView.reloadData()

        configureSidebarAppearance()
        notesTableView.backgroundColor = .textBackgroundColor
        notesScrollView.backgroundColor = .textBackgroundColor

        self.sidebarSplitView.autosaveName = "SidebarSplitView"
        self.splitView.autosaveName = "EditorSplitView"

        // Always show notes list at launch
        
        if (self.splitView.subviews[0].frame.width < 10) {
            self.splitView.setPosition(300, ofDividerAt: 0)
        }

        notesScrollView.scrollerStyle = .overlay
        sidebarScrollView.scrollerStyle = .overlay

        if let cell = search.cell as? NSSearchFieldCell {
            cell.searchButtonCell?.target = self
            cell.searchButtonCell?.action = #selector(openRecentPopup(_:))
        }

        DistributedNotificationCenter.default().addObserver(self, selector: #selector(onWakeNote(note:)), name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)

        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(onSleepNote(note:)),
            name: NSWorkspace.willSleepNotification, object: nil)

        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(onUserSwitch(note:)),
            name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)

        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(onScreenLocked(note:)),
            name: NSNotification.Name(rawValue: "com.apple.screenIsLocked"),
            object: nil
        )
        
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(onAccentColorChanged(note:)),
            name: NSNotification.Name(rawValue: "AppleColorPreferencesChangedNotification"),
            object: nil
        )

        DistributedNotificationCenter.default.addObserver(
            self,
            selector: #selector(onAccentColorChanged(note:)),
            name: NSNotification.Name(rawValue: "AppleInterfaceThemeChangedNotification"),
            object: nil
        )

    }

    public func restoreSidebar() {
        self.sidebarOutlineView.sidebarItems = Sidebar().getList()
        self.sidebarOutlineView.reloadData()

        self.storage.restoreProjectsExpandState()

        for project in self.storage.getProjects() {
            if project.isExpanded {
                self.sidebarOutlineView.expandItem(project)
            }
        }
    }

    public func configureSidebar() {
        if isVisibleSidebar() {
            self.restoreSidebar()
            
            if UserDefaultsManagement.lastSidebarItem != nil || UserDefaultsManagement.lastProjectURL != nil || Storage.shared().welcomeProject != nil {
                if let welcome = Storage.shared().welcomeProject  {
                    let item = self.sidebarOutlineView.row(forItem: welcome)
                    if item > -1 {
                        self.sidebarOutlineView.selectRowIndexes([item], byExtendingSelection: false)
                    }
                } else if let lastSidebarItem = UserDefaultsManagement.lastSidebarItem {
                    let sidebarItem = self.sidebarOutlineView.sidebarItems?.first(where: { ($0 as? SidebarItem)?.type.rawValue == lastSidebarItem })
                    let item = self.sidebarOutlineView.row(forItem: sidebarItem)
                    if item > -1 {
                        self.sidebarOutlineView.selectRowIndexes([item], byExtendingSelection: false)
                    }
                } else if let lastURL = UserDefaultsManagement.lastProjectURL, let project = self.storage.getProjectBy(url: lastURL) {
                    let item = self.sidebarOutlineView.row(forItem: project)
                    if item > -1 {
                        self.sidebarOutlineView.selectRowIndexes([item], byExtendingSelection: false)
                    }
                }
            }
        }
    }
    
    private func configureNoteList() {
        updateTable() {
            DispatchQueue.main.async {
                
                // Init first selected note for welcome
                if let note = Storage.shared().welcomeNote {
                    note.previewState = true
                    self.notesTableView.select(note: note)
                    
                    Storage.shared().welcomeNote = nil
                }
                
                self.restoreOpenedWindows()
                self.importAndCreate()
                
                DispatchQueue.global().async {
                    self.preLoadProjectsData()
                }
            }
        }
    }

    private func configureEditor() {
        self.editor.usesFindBar = true
        self.editor.isIncrementalSearchingEnabled = true

        editor.initTextStorage()
        editor.editorViewController = self
        
        self.editor.viewDelegate = self
        
        // configure editor view controller
        
        vcEditor = editor
        vcTitleLabel = titleLabel
        vcEditorScrollView = editAreaScroll
        vcNonSelectedLabel = nonSelectedLabel
        
        super.initView()
    }

    private func configureSidebarAppearance() {
        sidebarScrollView.backgroundColor = .underPageBackgroundColor
        sidebarScrollView.drawsBackground = true
        sidebarScrollView.contentView.drawsBackground = false
        if #available(macOS 11.0, *) {
            sidebarOutlineView.style = .sourceList
        } else {
            sidebarOutlineView.selectionHighlightStyle = .sourceList
        }
        // sourceList resets backgroundColor, so apply the color after the style.
        sidebarOutlineView.backgroundColor = .underPageBackgroundColor
    }

    private func configureEditorActionsGroup() {
        guard #available(macOS 26.0, *) else {
            // Preserve the original compact toolbar on pre-Tahoe AppKit.
            for button in [lockUnlock, previewButton, shareButton].compactMap({ $0 }) {
                for constraint in button.constraints where constraint.secondItem == nil
                    && (constraint.firstAttribute == .width || constraint.firstAttribute == .height) {
                    constraint.constant = 16
                }
            }
            return
        }

        for button in [lockUnlock, previewButton, shareButton].compactMap({ $0 }) {
            button.bezelStyle = .circular
            button.borderShape = .circle
            button.controlSize = .regular
            button.isBordered = true
            button.showsBorderOnlyWhileMouseInside = true
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleProportionallyDown
        }

        guard let stack = lockUnlock.superview as? NSStackView,
              let container = stack.superview else { return }

        NSLayoutConstraint.deactivate(container.constraints.filter {
            ($0.firstItem as? NSView) === stack || ($0.secondItem as? NSView) === stack
        })
        
        stack.removeFromSuperview()
        stack.spacing = 4
        stack.alignment = .centerY

        for (index, button) in [lockUnlock, previewButton].enumerated() {
            let separator = NSBox()
            separator.boxType = .separator
            separator.translatesAutoresizingMaskIntoConstraints = false
            stack.insertArrangedSubview(separator, at: index * 2 + 1)
            NSLayoutConstraint.activate([
                separator.widthAnchor.constraint(equalToConstant: 1),
                separator.heightAnchor.constraint(equalToConstant: 20)
            ])
            if button === lockUnlock {
                editorLockSeparator = separator
                separator.isHidden = lockUnlock.isHidden
            }
        }

        // AppKit manages the glass content view's frame. Keep the stack inside
        // a separate view so its padding doesn't compete with that layout.
        let content = NSView()
        content.addSubview(stack)
        let group = NSGlassEffectView()
        group.cornerRadius = 18
        group.contentView = content
        if #available(macOS 27.0, *) {
            group.effectIsInteractive = true
        }

        group.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(group)
        NSLayoutConstraint.activate([
            group.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            group.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            group.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            group.heightAnchor.constraint(equalToConstant: 36),
            group.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: 12),
            stack.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: content.centerYAnchor)
        ])
    }

    private func configureShortcuts() {
        GlobalShortcutMonitor.shared().register(UserDefaultsManagement.newNoteShortcut, withAction: {
            self.makeNoteShortcut()
        })
        
        GlobalShortcutMonitor.shared().register(UserDefaultsManagement.searchNoteShortcut, withAction: {
            self.searchShortcut()
        })
        
        GlobalShortcutMonitor.shared().register(UserDefaultsManagement.quickNoteShortcut, withAction: {
            self.quickNote(self)
        })
        
        GlobalShortcutMonitor.shared().register(UserDefaultsManagement.activateShortcut, withAction: {
            self.searchShortcut(activate: true)
        })
        
        NSEvent.addLocalMonitorForEvents(matching: NSEvent.EventTypeMask.flagsChanged) {
            return $0
        }
        
        NSEvent.addLocalMonitorForEvents(matching: NSEvent.EventTypeMask.keyDown) {
            if self.keyDown(with: $0) {
                return $0
            }

            return nil
        }
    }
    
    private func configureDelegates() {
        self.search.vcDelegate = self
        self.search.delegate = self.search
        self.sidebarSplitView.delegate = self
        self.sidebarOutlineView.viewDelegate = self
        
        if #available(macOS 10.14, *) {
            UNUserNotificationCenter.current().delegate = self
        }
    }
    
    // MARK: - Actions

    @IBAction public func openRecentPopup(_ sender: Any) {
        search.searchesMenu = search.generateRecentMenu()
        let general = search.searchesMenu!.item(at: 0)
        search.searchesMenu!.popUp(positioning: general, at: NSPoint(x: 5, y: search.frame.height + 7), in: search)
    }

    @IBAction func searchAndCreate(_ sender: Any) {
        AppDelegate.mainWindowController?.window?.makeKeyAndOrderFront(nil)
        
        guard let vc = ViewController.shared() else { return }

        if let view = NSApplication.shared.mainWindow?.firstResponder as? NSTextView, let textField = view.superview?.superview {

            if textField.isKind(of: SearchTextField.self) {
                if vc.search.searchesMenu != nil {
                    vc.search.searchesMenu = nil
                } else {
                    vc.search.searchesMenu = vc.search.generateRecentMenu()
                    let general = vc.search.searchesMenu!.item(at: 0)
                    vc.search.searchesMenu!.popUp(positioning: general, at: NSPoint(x: 5, y: vc.search.frame.height + 7), in: vc.search)

                    return
                }
            }
        }

        let size = UserDefaultsManagement.horizontalOrientation
            ? vc.splitView.subviews[0].frame.height
            : vc.splitView.subviews[0].frame.width

        if size == 0 {
            toggleNoteList(self)
        }
        
        vc.search.window?.makeFirstResponder(vc.search)
    }

    @IBAction func sortBy(_ sender: NSMenuItem) {
        if let id = sender.identifier {
            let key = String(id.rawValue.dropFirst(3))
            guard let sortBy = SortBy(rawValue: key) else { return }

            if sortBy.rawValue == UserDefaultsManagement.sort.rawValue {
                UserDefaultsManagement.sortDirection = !UserDefaultsManagement.sortDirection
            }

            UserDefaultsManagement.sort = sortBy

            if let submenu = sortByOutlet.submenu {
                for item in submenu.items {
                    item.state = NSControl.StateValue.off
                }
            }
            
            sender.state = NSControl.StateValue.on
            
            ViewController.shared()?.buildSearchQuery()
            ViewController.shared()?.updateTable()
        }
    }
        
    // Ask project password before move to encrypted
    public func moveReq(notes: [Note], project: Project, completion: @escaping (Bool) -> ()) {
        for note in notes {
            if note.isEncrypted() && project.isEncrypted {
                let alert = NSAlert()
                alert.alertStyle = .critical
                alert.informativeText = NSLocalizedString("You cannot move an already encrypted note to an encrypted directory. You must first decrypt the note and repeat the steps.", comment: "")
                alert.messageText = NSLocalizedString("Move error", comment: "")
                alert.runModal()
                return
            }
        }
        
        // Encrypted and locked
        if project.isEncrypted && project.isLocked() {
            getMasterPassword() { password in
                self.sidebarOutlineView.unlock(projects: [project], password: password)
                if project.password != nil {
                    DispatchQueue.main.async {
                        self.move(notes: notes, project: project)
                        
                        for note in notes {
                            note.encryptAndUnlock(password: password)
                        }
                        
                        completion(true)
                    }
                    return
                }
                
                completion(false)
            }
            return
        }
        
        self.move(notes: notes, project: project)
        
        // Encrypted and non locked
        if project.isEncrypted, let password = project.password {
            for note in notes {
                note.encryptAndUnlock(password: password)
            }
        }
        
        completion(true)
    }
    
    private func move(notes: [Note], project: Project) {
        let selectedRow = notesTableView.selectedRowIndexes.min()
        
        for note in notes {
            if note.project == project {
                continue
            }

            if note.isEncrypted() {
                _ = note.lock()
            }

            let destination = project.url.appendingPathComponent(note.name, isDirectory: false)

            note.moveImages(to: project)
            
            _ = note.move(to: destination, project: project)

            if !storage.searchQuery.isFit(note: note) {
                notesTableView.removeRows(notes: [note])

                if let i = selectedRow, i > -1 {
                    if notesTableView.countNotes() > i {
                        notesTableView.selectRow(i)
                    } else {
                        notesTableView.selectRow(notesTableView.countNotes() - 1)
                    }
                }
            }

            note.invalidateCache()
        }
        
        editor.clear()
    }

    override func viewDidResize() {
        guard let vc = ViewController.shared() else { return }
        vc.checkSidebarConstraint()

        super.viewDidResize()
    }

    func reloadSideBar() {
        guard let outline = sidebarOutlineView else { return }

        sidebarTimer.invalidate()
        sidebarTimer = Timer.scheduledTimer(timeInterval: 1.2, target: outline, selector: #selector(outline.reloadSidebar), userInfo: nil, repeats: false)
    }
        
    func setTableRowHeight() {
        notesTableView.rowHeight = CGFloat(21 + UserDefaultsManagement.cellSpacing)
        notesTableView.reloadData()
    }
            
    public func keyDown(with event: NSEvent) -> Bool {
        guard let mw = MainWindowController.shared() else { return false }

        guard self.alert == nil else {
            if event.keyCode == kVK_Escape, let unwrapped = alert {
                mw.endSheet(unwrapped.window)
                self.alert = nil
            }

            return true
        }

        if event.modifierFlags.contains(.shift)
            && event.modifierFlags.contains(.option)
            && event.keyCode == kVK_ANSI_N {

            createFolder(NSMenuItem())
            return false
        }
        
        // Return / Cmd + Return navigation
        if event.keyCode == kVK_Return {
            if let fr = NSApp.mainWindow?.firstResponder, self.alert == nil {
                if event.modifierFlags.contains(.command) {
                    if fr.isKind(of: NotesTableView.self) {
                        NSApp.mainWindow?.makeFirstResponder(self.sidebarOutlineView)

                        if sidebarOutlineView.selectedRowIndexes.count == 0 {
                            sidebarOutlineView.selectRowIndexes([0], byExtendingSelection: false)
                        } else {
                            sidebarOutlineView.selectRowIndexes(sidebarOutlineView.selectedRowIndexes, byExtendingSelection: false)
                        }

                        return false
                    }
                    
                    if fr.isKind(of: EditTextView.self) || fr.isKind(of: MPreviewView.self) {
                        NSApp.mainWindow?.makeFirstResponder(self.notesTableView)
                        return false
                    }
                } else {
                    if fr.isKind(of: SidebarOutlineView.self) {
                        self.notesTableView.selectCurrent()
                        NSApp.mainWindow?.makeFirstResponder(self.notesTableView)
                        return false
                    }
                    
                    if let note = editor.note, fr.isKind(of: NotesTableView.self) {
                        if note.container != .encryptedTextPack {
                            if vcEditor?.isPreviewEnabled() == true {
                                disablePreview()
                            }
                            NSApp.mainWindow?.makeFirstResponder(editor)
                        }
                        return false
                    }
                }
            }
            
            return true
        }
        
        // Tab / Control + Tab
        if event.keyCode == kVK_Tab {
            if event.modifierFlags.contains(.control) {
                self.notesTableView.window?.makeFirstResponder(self.notesTableView)
                return true
            }

            if let fr = NSApp.mainWindow?.firstResponder, fr.isKind(of: NotesTableView.self) {
                NSApp.mainWindow?.makeFirstResponder(self.notesTableView)
                return false
            }
        }
        
        if event.keyCode == kVK_Escape && event.modifierFlags.contains(.option) {
            editor.forceSystemAutocomplete = true
            (view.window?.firstResponder as? NSTextView)?.complete(nil)
            return true
        }
                
        // Focus search bar on ESC
        if (
            (
                event.keyCode == kVK_Escape
                || (
                    event.characters == "." &&
                    event.modifierFlags.contains(.command)
                )
            )
            && NSApplication.shared.mainWindow == NSApplication.shared.keyWindow
            && UserDefaultsManagement.shouldFocusSearchOnESCKeyDown
            && !editor.hasMarkedText()
        ) {
            self.view.window?.orderFront(nil)
            self.view.window?.makeKey()
            
            search.searchesMenu = nil

            if NSApplication.shared.mainWindow?.firstResponder === editor, editor.selectedRange().length > 0 {
                editor.selectedRange = NSRange(location: editor.selectedRange().upperBound, length: 0)
                return false
            }

            if let view = NSApplication.shared.mainWindow?.firstResponder as? NSTextView, let textField = view.superview?.superview, textField.isKind(of: NameTextField.self) {
                NSApp.mainWindow?.makeFirstResponder( self.notesTableView)
                return false
            }

            if let mView = self.editor.markdownView, mView.isFindPanelVisible {
                mView.hideFindPanel()
                NSApp.mainWindow?.makeFirstResponder(mView.webView)
                return false
            }
            
            if self.editAreaScroll.isFindBarVisible {
                cancelTextSearch()
                NSApp.mainWindow?.makeFirstResponder(editor)
                return false
            }

            // Renaming is in progress
            if titleLabel.isEditable {
                titleLabel.editModeOff()
                titleLabel.window?.makeFirstResponder(notesTableView)
                return false
            }

            UserDefaultsManagement.lastSidebarItem = nil
            UserDefaultsManagement.lastProjectURL = nil
            UserDefaultsManagement.lastSelectedURL = nil

            notesTableView.scroll(.zero)
            
            let hasSelectedNotes = notesTableView.selectedRow > -1
            let hasSelectedBarItem = sidebarOutlineView.selectedRow > -1
            
            if hasSelectedBarItem && hasSelectedNotes {
                UserDataService.instance.isNotesTableEscape = true
                notesTableView.deselectAll(nil)
                NSApp.mainWindow?.makeFirstResponder(search)
                return false
            }

            sidebarOutlineView.deselectAll(nil)
            sidebarOutlineView.scrollRowToVisible(0)
            cleanSearchAndEditArea()

            return true
        }

        // Search cmd-f
        if (event.characters?.unicodeScalars.first == "f" && event.modifierFlags.contains(.command) && !event.modifierFlags.contains(.control)) {
            if self.notesTableView.getSelectedNote() != nil {
                if search.stringValue.count > 0 {
                    let fullText = search.stringValue
                    let startIndex = fullText.startIndex
                    
                    let range = search.selectedRange
                    let selectionStart = fullText.index(startIndex, offsetBy: range.location)
                    
                    let textBefore = String(fullText[startIndex..<selectionStart])
                    
                    if !textBefore.isEmpty {
                        let pb = NSPasteboard(name: .find)
                        pb.declareTypes([.textFinderOptions, .string], owner: nil)
                        pb.setString(textBefore, forType: .string)
                    }
                }

                return true
            }
        }

        if let fr = mw.firstResponder, !fr.isKind(of: EditTextView.self), !fr.isKind(of: NSTextView.self), !event.modifierFlags.contains(.command),
            !event.modifierFlags.contains(.control) {

            if let char = event.characters {
                let newSet = CharacterSet(charactersIn: char)
                if newSet.isSubset(of: CharacterSet.alphanumerics) {
                    self.search.becomeFirstResponder()
                }
            }
        }

        if event.modifierFlags.contains(.control)
            && !event.modifierFlags.contains(.shift)
            && !event.modifierFlags.contains(.option) {

            switch event.characters?.unicodeScalars.first {
            case "1":
                sidebarOutlineView.selectRowIndexes([0], byExtendingSelection: false)
            case "2":
                sidebarOutlineView.selectRowIndexes([1], byExtendingSelection: false)
            case "3":
                sidebarOutlineView.selectRowIndexes([2], byExtendingSelection: false)
            case "4":
                sidebarOutlineView.selectRowIndexes([3], byExtendingSelection: false)
            case "5":
                sidebarOutlineView.selectRowIndexes([4], byExtendingSelection: false)
            default:
                return true
            }

            return false
        }

        if event.keyCode == kVK_RightArrow {
            if let fr = mw.firstResponder, fr.isKind(of: NotesTableView.self) {
                if let note = vcEditor?.note, note.isEncryptedAndLocked() {
                    unLock(notes: [note])
                    return true
                }
                
                if vcEditor?.isPreviewEnabled() == true {
                    NSApp.mainWindow?.makeFirstResponder(editor.markdownView)
                } else {
                    focusEditArea()
                }

                return false
            }
        }

        if event.keyCode == kVK_LeftArrow {
            if let fr = mw.firstResponder {
                if fr.isKind(of: MPreviewView.self) {
                    sidebarOutlineView.window?.makeFirstResponder(notesTableView)
                    return false
                }

                if fr.isKind(of: NotesTableView.self) {
                    sidebarOutlineView.window?.makeFirstResponder(sidebarOutlineView)

                    if sidebarOutlineView.selectedRowIndexes.count == 0 {
                        sidebarOutlineView.selectRowIndexes([0], byExtendingSelection: false)
                    }

                    return false
                }
            }
        }
        
        return true
    }

    @objc func onWakeNote(note: NSNotification) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }

            self.editor.invalidateLayout()
            self.editor.needsDisplay = true

            if self.restoreEditorFocusAfterWake {
                self.editor.window?.makeFirstResponder(self.editor)
            }

            self.editor.loadSelectedRange()
            self.restoreScrollPosition()

            self.restoreEditorFocusAfterWake = false
            self.isEditorStateLocked = false
        }
    }

    @IBAction func noteUp(_ sender: NSMenuItem) {
        NSApp.mainWindow?.makeFirstResponder(notesTableView)

        if titleLabel.isEditable {
            titleLabel.editModeOff()
            titleLabel.window?.makeFirstResponder(nil)
        }

        notesTableView.selectPrev()
    }

    @IBAction func noteDown(_ sender: NSMenuItem) {
        NSApp.mainWindow?.makeFirstResponder(notesTableView)

        if titleLabel.isEditable {
            titleLabel.editModeOff()
            titleLabel.window?.makeFirstResponder(nil)
        }

        notesTableView.selectNext()
    }

    @IBAction func sidebarUp(_ sender: NSMenuItem) {
        if titleLabel.isEditable {
            titleLabel.editModeOff()
            titleLabel.window?.makeFirstResponder(nil)
        }

        NSApp.mainWindow?.makeFirstResponder(sidebarOutlineView)

        guard let cgEvent = CGEvent(keyboardEventSource: .none, virtualKey: 126, keyDown: true) else { return }
        cgEvent.flags.remove(.maskShift)
        guard let nsEvent = NSEvent(cgEvent: cgEvent) else { return }
        sidebarOutlineView.keyDown(with: nsEvent)
    }

    @IBAction func sidebarDown(_ sender: NSMenuItem) {
        if titleLabel.isEditable {
            titleLabel.editModeOff()
            titleLabel.window?.makeFirstResponder(nil)
        }

        NSApp.mainWindow?.makeFirstResponder(sidebarOutlineView)

        guard let cgEvent = CGEvent(keyboardEventSource: .none, virtualKey: 125, keyDown: true) else { return }
        cgEvent.flags.remove(.maskShift)
        guard let nsEvent = NSEvent(cgEvent: cgEvent) else { return }
        sidebarOutlineView.keyDown(with: nsEvent)
    }

    @IBAction func makeNote(_ sender: SearchTextField) {
        guard let vc = ViewController.shared() else { return }
        
        if let type = vc.getSidebarType(), type == .Trash {
            vc.sidebarOutlineView.deselectAllRows()
        }

        _ = createNote(name: sender.stringValue)
        sender.stringValue = String()
    }
    
    @IBAction func fileMenuNewNote(_ sender: Any) {
        AppDelegate.mainWindowController?.window?.makeKeyAndOrderFront(nil)
        
        guard let vc = ViewController.shared() else { return }
        
        // Disable notes creation if folder encrypted
        if let project = vc.sidebarOutlineView.getSelectedProject(), project.isEncrypted, project.isLocked() {
            let menuItem = NSMenuItem()
            menuItem.identifier = NSUserInterfaceItemIdentifier("menu.newNote")
            vc.sidebarOutlineView.toggleFolderLock(menuItem)
            return
        }
        
        if let type = vc.getSidebarType(), type == .Trash {
            vc.sidebarOutlineView.deselectAllRows()
        }

        _ = vc.createNote()
    }
        
    @IBAction func fileName(_ sender: NSTextField) {
        guard let note = notesTableView.getNoteFromSelectedRow() else { return }

        let value = sender.stringValue
        let url = note.url
        
        let newName = sender.stringValue + "." + note.url.pathExtension
        let isSoftRename = note.url.lastPathComponent.lowercased() == newName.lowercased()
        
        if note.project.fileExist(fileName: value, ext: note.url.pathExtension), !isSoftRename {
            self.alert = NSAlert()
            guard let alert = self.alert else { return }

            let informativeText = NSLocalizedString("Note with name \"%@\" already exists in selected directory.", comment: "")

            alert.alertStyle = .critical
            alert.informativeText = String(format: informativeText, value)
            alert.runModal()
            
            note.parseURL()
            sender.stringValue = note.getTitleWithoutLabel()
            return
        }
        
        guard value.count > 0 else {
            sender.stringValue = note.getTitleWithoutLabel()
            return
        }
        
        sender.isEditable = false
        
        let newUrl = note.getNewURL(name: value)
        UserDataService.instance.focusOnImport = newUrl
        
        if note.url.path == newUrl.path {
            return
        }
        
        note.overwrite(url: newUrl)
        
        do {
            try FileManager.default.moveItem(at: url, to: newUrl)
            print("File moved from \"\(url.deletingPathExtension().lastPathComponent)\" to \"\(newUrl.deletingPathExtension().lastPathComponent)\"")
        } catch {
            note.overwrite(url: url)
        }
    }
            
    @IBAction func makeMenu(_ sender: Any) {
        guard let vc = ViewController.shared() else { return }
        
        if let type = vc.getSidebarType(), type == .Trash {
            vc.sidebarOutlineView.deselectAllRows()
        }
        
        _ = vc.createNote()
    }
        
    @IBAction func renameMenu(_ sender: Any) {
        guard let vc = ViewController.shared() else { return }
        vc.titleLabel.restoreResponder = vc.view.window?.firstResponder
        vc.switchTitleToEditMode()
    }
    
    @objc func switchTitleToEditMode() {
        guard let vc = ViewController.shared() else { return }

        if vc.notesTableView.selectedRow > -1 {
            vc.titleLabel.editModeOn()
            vc.titleBarAdditionalView.alphaValue = 0
            
            if let note = vc.editor.note, note.getFileName().isValidUUID {
                vc.titleLabel.stringValue = note.getFileName()
            }

            return
        }

        if let md = AppDelegate.mainWindowController {
            if let actionOnDoubleClick = UserDefaults.standard.object(forKey: "AppleActionOnDoubleClick") as? String {

                switch actionOnDoubleClick {
                case "Maximize":
                    md.maximizeWindow()
                case "Minimize":
                    md.window?.performMiniaturize(nil)
                default:
                    break
                }
            }
        }
    }

    @IBAction func toggleNoteList(_ sender: Any) {
        guard let vc = ViewController.shared() else { return }

        let size = UserDefaultsManagement.horizontalOrientation
            ? vc.splitView.subviews[0].frame.height
            : vc.splitView.subviews[0].frame.width

        if size == 0 {
            var size = UserDefaultsManagement.notesTableWidth
            if UserDefaultsManagement.notesTableWidth == 0 {
                size = 300
            }

            vc.splitView.shouldHideDivider = false
            vc.splitView.setPosition(size, ofDividerAt: 0)
        } else if vc.splitView.shouldHideDivider {
            vc.splitView.shouldHideDivider = false
            vc.splitView.setPosition(UserDefaultsManagement.notesTableWidth, ofDividerAt: 0)
        } else {
            UserDefaultsManagement.notesTableWidth = size

            vc.splitView.shouldHideDivider = true
            vc.splitView.setPosition(0, ofDividerAt: 0)

            DispatchQueue.main.async {
                vc.splitView.setPosition(0, ofDividerAt: 0)
            }
        }

        vc.editor.updateTextContainerInset()
    }
    
    @IBAction func toggleSidebar(_ sender: Any) {
        guard let vc = ViewController.shared() else { return }

        if isVisibleSidebar() {
            UserDefaultsManagement.sidebarTableWidth = vc.sidebarSplitView.subviews[0].frame.width
            vc.sidebarSplitView.setPosition(0, ofDividerAt: 0)
        } else {
            vc.sidebarSplitView.setPosition(UserDefaultsManagement.sidebarTableWidth, ofDividerAt: 0)

            vc.reloadSideBar()
        }

        vc.checkSidebarConstraint()
        vc.editor.updateTextContainerInset()
    }
    
    @IBAction func emptyTrash(_ sender: NSMenuItem) {
        let notes = storage.getAllTrash()
        for note in notes {
            _ = note.removeFile()
        }
        
        NSSound(named: "Pop")?.play()
    }
        
    @IBAction func lockAll(_ sender: Any) {
        let projects = storage.getProjects().filter({ $0.isEncrypted && !$0.isLocked() })
        sidebarOutlineView.lock(projects: projects)
        
        let editors = AppDelegate.getEditTextViews()
        var unlockedEditors = [EditTextView]()
        
        for editor in editors {
            if let note = editor.note, note.isUnlocked() {
                unlockedEditors.append(editor)
            }
        }
        
        for editor in unlockedEditors {
            editor.lockEncryptedView()
        }
    
        let notes = storage.noteList.filter({ $0.isUnlocked() })
        for note in notes {
            if note.lock() {
                removeTags(note: note)
                notesTableView.reloadRow(note: note)
            }
        }
        
        if let window = notesTableView.window, window == view.window {
            window.makeFirstResponder(notesTableView)
        }
    }
        
    @available(macOS 10.14, *)
    public func sendNotification() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.badge,.sound,.alert]) { granted, error in
            if error != nil {
                print("User permission is not granted : \(granted)")
            }
        }

        let content = UNMutableNotificationContent()
        content.title = "Upload over SSH done"
        content.sound = .default
   
        let date = Date().addingTimeInterval(1)
        let dateComponent = Calendar.current.dateComponents([.year,.month,.day,.hour,.minute,.second], from: date)
        let trigger = UNCalendarNotificationTrigger(dateMatching: dateComponent, repeats: false)
    
    
        let uuid = UUID().uuidString
        let request = UNNotificationRequest(identifier: uuid, content: content, trigger: trigger)
    
        center.add(request) { error in }
    }
        
    func controlTextDidEndEditing(_ obj: Notification) {
        guard let textField = obj.object as? NSTextField, textField == titleLabel else { return }
        
        if titleLabel.isEditable == true {
            titleLabel.editModeOff()
            fileName(titleLabel)
            view.window?.makeFirstResponder(notesTableView)
        }
        else {
            if let currentNote = notesTableView.getSelectedNote() {
                updateTitle(note: currentNote)
            }
        }
    }
    
    public func reSort(note: Note) {
        if !updateViews.contains(note) {
            updateViews.append(note)
        }

        rowUpdaterTimer.invalidate()
        rowUpdaterTimer = Timer.scheduledTimer(timeInterval: 1.2, target: self, selector: #selector(updateTableViews), userInfo: nil, repeats: false)
    }

    public func removeForever() {
        guard let vc = ViewController.shared() else { return }
        guard let notes = vc.notesTableView.getSelectedNotes() else { return }
        guard let window = MainWindowController.shared() else { return }

        vc.alert = NSAlert()

        guard let alert = vc.alert else { return }

        alert.messageText = String(format: NSLocalizedString("Are you sure you want to irretrievably delete %d note(s)?", comment: ""), notes.count)

        alert.informativeText = NSLocalizedString("This action cannot be undone.", comment: "")
        alert.addButton(withTitle: NSLocalizedString("Remove note(s)", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
        alert.beginSheetModal(for: window) { (returnCode: NSApplication.ModalResponse) -> Void in
            if returnCode == NSApplication.ModalResponse.alertFirstButtonReturn {
                let selectedRow = vc.notesTableView.selectedRowIndexes.min()
                vc.editor.clear()
                vc.storage.removeNotes(notes: notes, completely: true) { _ in
                    DispatchQueue.main.async {
                        vc.notesTableView.removeRows(notes: notes)
                        if let i = selectedRow, i > -1 {
                            vc.notesTableView.selectRow(i)
                        }
                    }
                }
            }

            vc.alert = nil
        }
    }
    
    @objc private func updateTableViews() {
        let editors = AppDelegate.getEditTextViews()
        
        notesTableView.beginUpdates()
        for note in updateViews {
            notesTableView.reloadRowSync(note: note)

            if search.stringValue.count == 0 {
                sortAndMove(note: note)
            }
            
            // Reloading nstextview in multiple windows
            
            for editor in editors {
                if let window = editor.window, let editorNote = editor.note, editorNote == note {
                    if editor.viewDelegate != nil { // Main window
                        self.updateCounters(note: editorNote)
                    }
                    
                    if !editor.isLastEdited, !window.isKeyWindow {
                        editor.editorViewController?.refillEditArea(force: true)
                    }
                }
            }
        }

        updateViews.removeAll()
        notesTableView.endUpdates()
    }
        
    public func updateCounterVisibility() {
        let hideCounters = UserDefaultsManagement.hideCounters
        let hideNotesCounter = hideCounters || UserDefaultsManagement.horizontalOrientation

        notesCounterViewHeight.constant = hideNotesCounter ? 0 : 45
        notesCounter.superview?.isHidden = hideNotesCounter
        editorCounterViewHeight.constant = hideCounters ? 0 : 45
        editorCounterTopSpacing.constant = hideCounters ? 0 : 2
        counter.superview?.isHidden = hideCounters
    }

    public func updateCounters(note: Note? = nil, charRange: NSRange? = nil) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.updateCounters(note: note, charRange: charRange)
            }
            return
        }

        guard let note = note else {
            self.counter.stringValue = String()
            return
        }

        // NSMutableAttributedString is not safe to read while the editor mutates it.
        // Take an immutable snapshot on the main thread and only count that snapshot
        // in the background operation.
        let content = note.content.string
        
        counterQueue.cancelAllOperations()
        
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak self] in
            var title = String()
            
            if let charRange = charRange, charRange.length > 0 {
                if let string = content.substring(nsRange: charRange) {
                    title = "W: \(string.countWords()) | C: \(string.countChars())"
                    
                }
            } else {
                title = "W: \(content.countWords()) | C: \(content.countChars())"
            }
            
            if operation.isCancelled { return }
            
            DispatchQueue.main.async {
                self?.counter.stringValue = title
            }
        }
            
        counterQueue.addOperation(operation)
    }
    
    
    public func updateNotesCounter() {
        var i = 0
        
        if notesTableView.selectedRowIndexes.count > 0 {
            i = notesTableView.selectedRowIndexes.count
        } else {
            i = notesTableView.countNotes()
        }
        
        notesCounter.stringValue = "N: \(i)"
    }
    
    func getSidebarType() -> SidebarItemType? {
        let sidebarItem = sidebarOutlineView.item(atRow: sidebarOutlineView.selectedRow) as? SidebarItem
        
        if let type = sidebarItem?.type {
            return type
        }
        
        return nil
    }
    
    public func getSidebarItem() -> SidebarItem? {
        if let sidebarItem = sidebarOutlineView.item(atRow: sidebarOutlineView.selectedRow) as? SidebarItem {
            return sidebarItem
        }
        
        return nil
    }

    func updateTable(completion: @escaping () -> Void = {}) {

        let timestamp = Date().toMillis()

        self.search.timestamp = timestamp
        self.searchQueue.cancelAllOperations()

        let query = storage.searchQuery
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak self] in
            guard let self = self else {return}

            let projects = query.projects
            for project in projects {
                self.preLoadNoteTitles(in: project)
            }

            let source = self.storage.noteList
            var notes = [Note]()

            for note in source {
                if operation.isCancelled {
                    completion()
                    return
                }

                if query.isFit(note: note) {
                    notes.append(note)
                }
            }
            
            let orderedNotesList = self.storage.sortNotes(noteList: notes, operation: operation, query: query)

            DispatchQueue.main.async {
                guard !operation.isCancelled else { return }

                // NotesTableView owns AppKit state and its backing array must only
                // be read or mutated on the main thread.
                if orderedNotesList == self.notesTableView.getNoteList() {
                    if self.lastRenderedSortBy != query.sortBy {
                        self.lastRenderedSortBy = query.sortBy
                        self.notesTableView.enumerateAvailableRowViews { rowView, row in
                            guard row < orderedNotesList.count,
                                  rowView.numberOfColumns > 0,
                                  let cell = rowView.view(atColumn: 0) as? NoteCellView else {
                                return
                            }
                            cell.date.stringValue = orderedNotesList[row].getDateForLabel()
                        }
                    }

                    // Important for cleanSearchAndEditArea completion handling.
                    completion()
                    return
                }

                if orderedNotesList.isEmpty {
                    self.editor.clear()
                }

                // Preserve selection if search finishes after a click on a result.
                let selectedNotes = self.notesTableView.getSelectedNotes() ?? []
                let selectedIndexes = IndexSet(orderedNotesList.indices.filter { index in
                    selectedNotes.contains { $0 === orderedNotesList[index] }
                })

                self.lastRenderedSortBy = query.sortBy
                self.notesTableView.setNoteList(notes: orderedNotesList)
                self.notesTableView.reloadData()
                self.notesTableView.selectRowIndexes(selectedIndexes, byExtendingSelection: false)
                self.updateNotesCounter()
                completion()
            }
        }
        
        self.searchQueue.addOperation(operation)
    }

    /*
     Load titles in cases sort by Title
     */
    private func preLoadNoteTitles(in project: Project) {
        if (UserDefaultsManagement.sort == .title || project.settings.sortBy == .title) && project.settings.isFirstLineAsTitle() {
            let notes = storage.noteList.filter({ $0.project == project })
            for note in notes {
                if !note.isLoaded {
                    note.load()
                }
                
                note.loadPreviewInfo()
            }
        }
    }
    
    public func reloadFonts() {
        let webkitPreview = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("wkPreview")
        try? FileManager.default.removeItem(at: webkitPreview)

        Storage.shared().resetCacheAttributes()

        let editors = AppDelegate.getEditTextViews()
        for editor in editors {
            if let evc = editor.editorViewController {
                MPreviewView.template = nil
                NotesTextProcessor.resetCaches()
                evc.refillEditArea(force: true)
            }
        }
    }

    public func buildSearchQuery() {
        let searchQuery = SearchQuery()
        let filter = search.stringValue

        var projects = [Project]()
        var tags = [String]()
        var type: SidebarItemType?

        if let sidebarProjects = sidebarOutlineView.getSidebarProjects() {
            projects = sidebarProjects
        }
        
        // Iniot welcome project
        if let project = Storage.shared().welcomeProject {
            projects = [project]
        }

        if let sidebarTags = sidebarOutlineView.getSidebarTags() {
            tags = sidebarTags
            
            let currentModifiers = NSEvent.modifierFlags
            let isCommandPressed = currentModifiers.contains(.command)
            let isShiftPressed = currentModifiers.contains(.shift)
            
            if isCommandPressed && isShiftPressed {
                searchQuery.tagsModifierAnd(true)
            }
        }

        if let sidebarTableView = self.sidebarOutlineView {
            let indexPaths = sidebarTableView.selectedRowIndexes

            for indexPath in indexPaths {
                if let item = sidebarTableView.item(atRow: indexPath) as? SidebarItem {
                    if item.type == .All ||
                        item.type == .Untagged ||
                        item.type == .Todo ||
                        item.type == .Trash ||
                        item.type == .Inbox {

                        type = item.type
                    }
                }
            }
        }

        if projects.count == 0 && type == nil {
            let firstSidebarItem = sidebarOutlineView.sidebarItems?.first as? SidebarItem
            type = firstSidebarItem?.type == .Inbox && filter.isEmpty ? .Inbox : .All
        }

        searchQuery.projects = projects
        searchQuery.tags = tags
        searchQuery.setFilter(filter)

        if let type = type {
            searchQuery.setType(type)
        }

        self.storage.setSearchQuery(value: searchQuery)
    }

    @objc func selectNullTableRow(note: Note) {
        self.selectRowTimer.invalidate()
        self.selectRowTimer = Timer.scheduledTimer(timeInterval: TimeInterval(0.2), target: self, selector: #selector(self.selectRowInstant), userInfo: note, repeats: false)
    }

    @objc private func selectRowInstant(_ timer: Timer) {
        if let note = timer.userInfo as? Note {
            if let i = self.notesTableView.getIndex(for: note) {
                notesTableView.selectRowIndexes([i], byExtendingSelection: false)
                notesTableView.scrollRowToVisible(i)
            }
        }
    }
        
    func focusTable() {
        let index = self.notesTableView.selectedRow > -1 ? self.notesTableView.selectedRow : 0
        self.notesTableView.window?.makeFirstResponder(self.notesTableView)
        self.notesTableView.selectRowIndexes([index], byExtendingSelection: false)
        self.notesTableView.scrollRowToVisible(index)
    }
    
    func cleanSearchAndEditArea(shouldBecomeFirstResponder: Bool = true, completion: (() -> ())? = nil) {
        search.stringValue = ""
        search.lastSearchQuery = ""

        if shouldBecomeFirstResponder {
            search.becomeFirstResponder()
        }

        notesTableView.selectRowIndexes(IndexSet(), byExtendingSelection: false)
        editor.clear()
        updateCounters(note: nil)

        self.buildSearchQuery()
        self.updateTable() {
            DispatchQueue.main.async {
                if shouldBecomeFirstResponder {
                    self.sidebarOutlineView.reloadTags()
                }

                if let completion = completion {
                    completion()
                    return
                }
            }
        }
    }
    
    func makeNoteShortcut() {
        let clipboard = NSPasteboard.general.string(forType: NSPasteboard.PasteboardType.string)
        
        if let clipboard = clipboard {
            _ = createNote(content: clipboard)
            
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                guard settings.authorizationStatus == .notDetermined else { return }

                UNUserNotificationCenter.current().requestAuthorization(
                    options: [.alert, .sound]
                ) { _, _ in }
            }

            let content = UNMutableNotificationContent()
            content.title = NSLocalizedString("Clipboard successfully saved", comment: "")
            content.body = clipboard
            content.sound = .default

            UNUserNotificationCenter.current().add(
                UNNotificationRequest(
                identifier: UUID().uuidString,
                content: content,
                trigger: nil
            ))
        }
    }
    
    func searchShortcut(activate: Bool = false) {
        guard let mainWindow = MainWindowController.shared() else { return }

        if (
            NSApplication.shared.isActive
            && !NSApplication.shared.isHidden
            && !mainWindow.isMiniaturized
        ) {
            NSApplication.shared.hide(nil)
            return
        }

        UserDefaultsManagement.lastScreenX = nil
        UserDefaultsManagement.lastScreenY = nil

        NSApp.activate(ignoringOtherApps: true)
        mainWindow.makeKeyAndOrderFront(self)
        
        guard let controller = mainWindow.contentViewController as? ViewController
            else { return }
        
        if !activate {
            mainWindow.makeFirstResponder(controller.search)
        }
    }
        
    public func sortAndMove(note: Note, project: Project? = nil) {
        guard let srcIndex = notesTableView.getIndex(for: note) else { return }
        let notes = notesTableView.getNoteList()

        let resorted = storage.sortNotes(noteList: notes)
        guard let dstIndex = resorted.firstIndex(of: note) else { return }

        if srcIndex != dstIndex {
            notesTableView.moveRow(at: srcIndex, to: dstIndex)
            notesTableView.setNoteList(notes: resorted)
            notesTableView.scrollRowToVisible(dstIndex)
        }
    }
    
    func pin(selectedNotes: [Note], toggle: Bool = false) {
        if selectedNotes.count == 0 {
            return
        }

        var state = notesTableView.getNoteList()
        var updatedNotes = [(Int, Note)]()
        
        for selectedNote in selectedNotes {
            guard let atRow = notesTableView.getIndex(for: selectedNote),
                  let rowView = notesTableView.rowView(atRow: atRow, makeIfNecessary: false) as? NoteRowView,
                  let cell = rowView.view(atColumn: 0) as? NoteCellView else { continue }
            
            updatedNotes.append((atRow, selectedNote))
            
            if toggle {
                selectedNote.togglePin()
            }
            
            cell.renderPin()
        }

        let resorted = storage.sortNotes(noteList: notesTableView.getNoteList())

        notesTableView.beginUpdates()
        let nowPinned = updatedNotes.filter { _, note in note.isPinned }
        for (row, note) in nowPinned {
            guard let newRow = resorted.firstIndex(where: { $0 === note }) else { continue }
            notesTableView.moveRow(at: row, to: newRow)
            let toMove = state.remove(at: row)
            state.insert(toMove, at: newRow)
        }

        let nowUnpinned = updatedNotes
            .filter({ (_, note) -> Bool in !note.isPinned })
            .compactMap({ (_, note) -> (Int, Note)? in
                guard let curRow = state.firstIndex(where: { $0 === note }) else { return nil }
                return (curRow, note)
            })
        for (row, note) in nowUnpinned.reversed() {
            guard let newRow = resorted.firstIndex(where: { $0 === note }) else { continue }
            notesTableView.moveRow(at: row, to: newRow)
            let toMove = state.remove(at: row)
            state.insert(toMove, at: newRow)
        }

        notesTableView.setNoteList(notes: resorted)
        notesTableView.endUpdates()
        
        //notesTableView.reloadData()
        //notesTableView.selectRowIndexes(newIndexes, byExtendingSelection: false)
    }

    func external(selectedNotes: [Note]) {
        if selectedNotes.count == 0 {
            return
        }
        
        for note in selectedNotes {
            var path = note.url.path
            if note.isTextBundle() && !note.isUnlocked(), let url = note.getContentFileURL() {
                path = url.path
            }

            NSWorkspace.shared.openFile(path, withApplication: UserDefaultsManagement.externalEditor)
        }
    }
    
    private func loadBookmarks(data: Data?) {
        if let accessData = data,
            let bookmarks = try? NSKeyedUnarchiver.unarchivedObject(ofClasses: [NSDictionary.self, NSURL.self, NSData.self], from: accessData) as? [URL: Data] {

            for bookmark in bookmarks {
                var isStale = false
                
                do {
                    let url = try URL.init(resolvingBookmarkData: bookmark.value, options: NSURL.BookmarkResolutionOptions.withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &isStale)
                    
                    if !url.startAccessingSecurityScopedResource() {
                        print("RSA key not available: \(url.path)")
                    } else {
                        print("Access for RSA key is successfull restored \(url)")
                    }
                } catch {
                    print("Error restoring sftp bookmark: \(error)")
                }
            }
        }
    }

    func loadSortBySetting() {
        let viewLabel = NSLocalizedString("View", comment: "Menu")
        let sortByLabel = NSLocalizedString("Sort by", comment: "View menu")

        guard
            let menu = NSApp.menu,
            let view = menu.item(withTitle: viewLabel),
            let submenu = view.submenu,
            let sortMenu = submenu.item(withTitle: sortByLabel),
            let sortItems = sortMenu.submenu else {
            return
        }
        
        let sort = UserDefaultsManagement.sort
        
        for item in sortItems.items {
            item.state = item.identifier?.rawValue == "SB.\(sort.rawValue)" ? .on : .off
        }
    }
    
    func registerKeyValueObserver() {
        let store = NSUbiquitousKeyValueStore.default

        NotificationCenter.default.addObserver(self,
            selector: #selector(ubiquitousKeyValueStoreDidChange(_:)),
            name: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: store)

        if !store.synchronize() {
            NSLog("iCloud key-value store is unavailable")
        }
    }
    
    @objc func ubiquitousKeyValueStoreDidChange(_ notification: NSNotification) {
        if let keys = notification.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String] {
            for key in keys {
                if key == "co.fluder.fsnotes.pins.shared" {
                    let result = storage.restoreCloudPins()

                    DispatchQueue.main.async {
                        if let added = result.added {
                            ViewController.shared()?.pin(selectedNotes: added)
                        }

                        if let removed = result.removed {
                            ViewController.shared()?.pin(selectedNotes: removed)
                        }
                    }
                }
                
                if key == "sortBy" || key == "sortDirection" {
                    DispatchQueue.main.async {
                        self.loadSortBySetting()
                        self.buildSearchQuery()
                        self.updateTable()
                    }
                }

                if key.startsWith(string: "es.fsnot.project-settings") {
                    let settingsKey = key.replacingOccurrences(of: "es.fsnot.project-settings", with: "")
                    if let project = storage.getProjectBy(settingsKey: settingsKey) {
                        project.reloadSettings()

                        DispatchQueue.main.async {
                            self.buildSearchQuery()
                            self.updateTable()

                            if let result = project.loadWebAPI() {
                                let toReload = result.0 + result.1

                                for note in toReload {
                                    ViewController.shared()?.notesTableView.reloadRow(note: note)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    
    func checkSidebarConstraint() {
        let sidebarHidden = sidebarSplitView.subviews[0].frame.width <= 50
        let fullScreen = search.window?.styleMask.contains(.fullScreen) == true
        searchTopConstraint.constant = search.headerVerticalPadding
            + (sidebarHidden && !fullScreen ? 24 : 0)
    }
            
    @IBAction func sidebarItemVisibility(_ sender: NSMenuItem) {
        sender.state = sender.state == .on ? .off : .on
        let isChecked = sender.state == .on

        switch sender.tag {
            case 1:
                UserDefaultsManagement.sidebarVisibilityInbox = isChecked
            case 2:
                UserDefaultsManagement.sidebarVisibilityNotes = isChecked
            case 3:
                UserDefaultsManagement.sidebarVisibilityTodo = isChecked
            case 5:
                UserDefaultsManagement.sidebarVisibilityTrash = isChecked
            case 6:
                UserDefaultsManagement.sidebarVisibilityUntagged = isChecked
            default:
                break
        }

        ViewController.shared()?.sidebarOutlineView.reloadSidebar()
    }

    @IBAction func prevHistory(_ sender: NSMenuItem) {
        guard let vc = ViewController.shared() else { return }

        if vc.notesTableView.historyPosition > 0 {
            let prev = vc.notesTableView.historyPosition - 1
            let prevUrl = vc.notesTableView.history[prev]

            if let note = Storage.shared().getBy(url: prevUrl) {
                vc.notesTableView.saveNavigationHistory(note: note)
                vc.cleanSearchAndEditArea(completion: { () -> Void in
                    vc.notesTableView.selectRowAndSidebarItem(note: note)
                })
            }

            vc.notesTableView.historyPosition = prev
        }
    }

    @IBAction func nextHistory(_ sender: NSMenuItem) {
        guard let vc = ViewController.shared() else { return }

        if vc.notesTableView.historyPosition < vc.notesTableView.history.count - 1 {
            let next = vc.notesTableView.historyPosition + 1
            let nextUrl = vc.notesTableView.history[next]

            if let note = Storage.shared().getBy(url: nextUrl) {
                vc.cleanSearchAndEditArea(completion: { () -> Void in
                    vc.notesTableView.selectRowAndSidebarItem(note: note)
                })
            }

            vc.notesTableView.historyPosition = next
        }
    }

    func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
        for item in menu.items {
            if item.title == NSLocalizedString("Copy Link", comment: "")  {
                item.action = #selector(NSText.copy(_:))
            }
                        
            if item.title == NSLocalizedString("Font", comment: "")
                || item.title == "Make Link"
                || item.title == NSLocalizedString("Make Link", comment: "") {
                menu.removeItem(item)
            }
        }

        return menu
    }

    func splitViewWillResizeSubviews(_ notification: Notification) {
        editor.updateTextContainerInset()
    }

    public static func shared() -> ViewController? {
        return AppDelegate.mainWindowController?.window?.contentViewController as? ViewController
    }

    public func copy(project: Project, url: URL) -> URL {
        let fileName = url.lastPathComponent
        let destination = project.url.appendingPathComponent(fileName)

        do {
            try FileManager.default.copyItem(at: url, to: destination)
            return destination
        } catch {
            let dst = NameHelper.generateCopy(file: url, dstDir: project.url)
            try? FileManager.default.copyItem(at: url, to: dst)
            return dst
        }
    }

    @objc func onSleepNote(note: NSNotification) {
        saveEditorStateBeforeSleep()

        if UserDefaultsManagement.lockOnSleep {
            lockAll(self)
        }
    }

    @objc func onScreenLocked(note: NSNotification) {
        saveEditorStateBeforeSleep()

        if UserDefaultsManagement.lockOnScreenActivated{
            lockAll(self)
        }
    }

    private func saveEditorStateBeforeSleep() {
        guard !isEditorStateLocked else { return }

        restoreEditorFocusAfterWake = editor.window?.firstResponder === editor
        editor.saveSelectedRange()
        editor.isScrollPositionSaverLocked = true
        isEditorStateLocked = true
    }
    
    @objc func onAccentColorChanged(note: NSNotification) {
        sidebarOutlineView.reloadSidebar()
    }

    @objc func onUserSwitch(note: NSNotification) {
        if UserDefaultsManagement.lockOnUserSwitch {
            lockAll(self)
        }
    }

    override func restoreUserActivityState(_ userActivity: NSUserActivity) {
        guard let name = userActivity.userInfo?["note-file-name"] as? String,
            let state = userActivity.userInfo?["state"] as? String,
            let note = Storage.shared().getBy(name: name)
        else { return }

        vcEditor?.changePreviewState(state == "preview")
        
        note.previewState = state == "preview"

        notesTableView.selectRowAndSidebarItem(note: note)
    }

    /*
     Needs update UserActivity if selection did change
     */
    func textViewDidChangeSelection(_ notification: Notification) {
        guard let textView = notification.object as? NSTextView else { return }

        if !isEditorStateLocked,
           textView.window?.firstResponder == textView {
            let range = editor.selectedRange()
            if let editor = self.editor, let note = editor.note {
                self.updateCounters(note: note, charRange: range)
            }
            
            // Save position
            editor.note?.setSelectedRange(range: textView.selectedRange())
        }
    
        editor.userActivity?.needsSave = true
    }

    @objc func doubleClickOnNotesTable() {
        let selected = notesTableView.clickedRow

        if (selected < 0) {
            return
        }

        if let note = notesTableView.getNote(at: selected) {
            openInNewWindow(note: note)
        }
    }
    
    public func restoreOpenedWindows() {
        guard let documentDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        let projectsDataUrl = documentDir.appendingPathComponent("editors.settings")
        
        guard let data = try? Data(contentsOf: projectsDataUrl) else { return }
        guard let unarchivedData = try? NSKeyedUnarchiver.unarchivedObject(ofClasses: [NSArray.self, NSDictionary.self, NSString.self, NSData.self, NSNumber.self, NSURL.self], from: data) as? [[String: Any]] else { return }

        var mainKey = false
        for item in unarchivedData.reversed() {
            guard let url = item["url"] as? URL,
                  let frameData = item["frame"] as? Data,
                  let main = item["main"] as? Bool,
                  let isKeyWindow = item["key"] as? Bool,
                  let preview = item["preview"] as? Bool,
                  let note = self.storage.getBy(url: url)
            else { continue }
            
            if main {
                if isKeyWindow {
                    mainKey = true
                }
                
                editor.changePreviewState(preview)
                
                if let i = self.notesTableView.getIndex(for: note) {
                    note.previewState = self.editor.isPreviewEnabled()
                    
                    self.notesTableView.saveNavigationHistory(note: note)
                    self.notesTableView.selectRow(i)
                    self.notesTableView.scrollRowToVisible(i)

                    // selectRow(_:) fills the editor asynchronously. Restore the
                    // first responder only after the note and its text storage
                    // are ready, otherwise becomeFirstResponder() cannot restore
                    // the saved selection for the initially opened note.
                    DispatchQueue.main.async {
                        self.editor.window?.makeFirstResponder(self.editor)
                        self.editor.loadSelectedRange()
                    }
                }
            } else {
                guard let frame = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSValue.self, from: frameData)?.rectValue else { continue }

                self.openInNewWindow(note: note, frame: frame, preview: preview)
           }
        }
        
        if mainKey {
            NSApp.activate(ignoringOtherApps: true)
            self.view.window?.makeKeyAndOrderFront(self)
        }
    }
    
    // Important call after initial updateTable
    
    public func importAndCreate() {
        if let appDelegate = NSApplication.shared.delegate as? AppDelegate {

            // fsnotes://find

            if let url = appDelegate.url {
                appDelegate.url = nil
                appDelegate.search(url: url)
                return
            }

            // Open files in the app

            if let urls = appDelegate.urls {
                appDelegate.importNotes(urls: urls)
                return
            }

            // fsnotes://new/?title=URI-title&txt=URI-content

            let name = appDelegate.newName
            let content = appDelegate.newContent

            if nil != name || nil != content {
                if let note = self.createNote(name: name ?? "", content: content ?? "", openInNewWindow: appDelegate.newWindow), appDelegate.newWindow {
                    openInNewWindow(note: note)
                }
            }
        }
    }
    
    public func isVisibleNoteList() -> Bool {
        guard let vc = ViewController.shared() else { return false }

        let size = UserDefaultsManagement.horizontalOrientation
            ? vc.splitView.subviews[0].frame.height
            : vc.splitView.subviews[0].frame.width
        
        if size == 0 || vc.splitView.shouldHideDivider {
            return false
        }
        
        return true
    }
    
    public func isVisibleSidebar() -> Bool {
        guard let vc = ViewController.shared() else { return false }

        let size = Int(vc.sidebarSplitView.subviews[0].frame.width)
        
        return size != 0
    }

    private func cacheGitRepositories() {
        _ = Storage.shared().getProjects().filter({ $0.hasRepository() }).map({
            $0.cacheHistory()
        })
    }
}
