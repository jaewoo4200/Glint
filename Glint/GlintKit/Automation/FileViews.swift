// Adapted from skjing123-sketch/Effi v0.1.1 · FileViews.swift (used with permission).
import SwiftUI
import GlintAutomationCore

struct FolderControl: View {
    @EnvironmentObject var model: AutomationModel
    let sort: Bool
    private var url: URL? { sort ? model.preferences.root : model.preferences.downloads }
    var body: some View {
        HStack(spacing: 12) {
            Symbol(icon: "folder.fill")
            VStack(alignment: .leading, spacing: 4) {
                Text(sort ? automationText("분류할 폴더", "Folder to organize") : automationText("설치 파일 검사 폴더", "Installer scan folder")).fontWeight(.semibold)
                Text(url.map(displayPath) ?? (sort ? automationText("바탕화면 또는 원하는 폴더를 선택하세요.", "Choose Desktop or another folder.") : automationText("다운로드 폴더 등을 선택하세요.", "Choose Downloads or another folder.")))
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .help(url?.path ?? "")
            }
            Spacer()
            if let url {
                Reveal(url: url)
                Button(automationText("해제", "Remove")) {
                    if sort {
                        model.preferences.autoSort = false
                        model.preferences.root = nil
                        model.preferences.rootIdentity = nil
                        model.files = []
                        model.filesChecked = nil
                        model.protectedCount = 0
                    } else {
                        model.preferences.downloads = nil
                        model.installers = []
                        model.installersChecked = nil
                    }
                }
            }
            Button(url == nil ? automationText("폴더 선택…", "Choose Folder…") : automationText("변경…", "Change…")) { model.chooseFolder(forSorting: sort) }
                .buttonStyle(.borderedProminent)
        }
    }
}

struct SortView: View {
    @EnvironmentObject var model: AutomationModel
    @State private var picked: Set<URL> = []
    @State private var enable = false
    @State private var confirmUndo = false
    @State private var undoID: UUID?
    @State private var singleID: UUID?
    @State private var resetJournal = false
    @State private var confirmMove = false
    private var selected: [OrganizationItem] { model.files.filter { picked.contains($0.id) } }

    var body: some View {
        Panel {
            FolderControl(sort: true)
            Divider()
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(automationText("5분마다 자동 분류", "Organize automatically every 5 minutes")).fontWeight(.semibold)
                    Note(text: automationText("연속 두 번 확인한 파일을 한 번에 최대 25개까지 같은 폴더 안에서 이동합니다.", "Moves up to 25 files within this folder after two matching checks."))
                }
                Spacer()
                Toggle(automationText("자동 분류", "Automatic sorting"), isOn: Binding(get: { model.preferences.autoSort }, set: { on in
                    if on { enable = true } else { model.preferences.autoSort = false }
                })).labelsHidden().toggleStyle(.switch).controlSize(.small).disabled(model.filesChecked == nil || model.journalBlocked)
            }
            .alert(automationText("자동 분류를 켤까요?", "Turn on automatic sorting?"), isPresented: $enable) {
                Button(automationText("취소", "Cancel"), role: .cancel) {}
                Button(automationText("자동 분류 켜기", "Turn On Automatic Sorting")) { model.preferences.autoSort = true }
            } message: {
                Text(automationText("미리보기 선택과 관계없이 이 폴더의 모든 분류 가능 파일과 새 파일을 이동합니다. 다른 앱의 최근 파일 경로나 연결이 달라질 수 있습니다.", "All eligible files, including new files, will be moved regardless of your preview selection. Recent file links in other apps may change."))
            }
        }
        if model.journalBlocked {
            Panel {
                Head(title: automationText("복구 기록 확인 필요", "Review recovery information"))
                Note(text: automationText("기록을 확인할 때까지 분류를 중지합니다. 원본과 대상 폴더를 확인하세요.", "Sorting is paused. Review both locations before continuing."))
                if let url = model.journalURL {
                    HStack {
                        Reveal(url: url)
                        Button(automationText("다시 확인", "Retry")) { model.installRecovery(at: url) }
                        Button(automationText("기록 격리…", "Archive journal…")) { resetJournal = true }
                    }.disabled(model.busy != nil)
                }
            }
            .alert(automationText("복구 기록을 별도로 보관할까요?", "Archive recovery journal?"), isPresented: $resetJournal) {
                Button(automationText("취소", "Cancel"), role: .cancel) {}
                Button(automationText("보관 후 새로 시작", "Archive and reset")) { model.archiveBlockedJournal() }
            } message: {
                Text(automationText("파일은 이동하지 않습니다. 기존 분류 취소 정보는 별도 파일에 보관되며 화면에서는 사라집니다.", "Your files stay in place. Previous undo data is archived and removed from this list."))
            }
        } else if !model.undoBatches.isEmpty {
            Panel(inset: 15) {
                Head(title: automationText("분류 되돌리기", "Undo sorting"))
                ForEach(model.undoBatches.reversed(), id: \.moves.first?.id) { batch in
                    DisclosureGroup {
                        ForEach(batch.moves) { move in
                            HStack {
                                Text(move.destination.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Button(automationText("이 파일 복원", "Restore file")) {
                                    undoID = batch.moves.first?.id; singleID = move.id; confirmUndo = true
                                }
                            }
                        }
                    } label: {
                        HStack {
                            Text(displayPath(batch.root)).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(batch.date.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                            Button(automationText("\(batch.moves.count)개 복원", "Restore \(batch.moves.count)")) {
                                undoID = batch.moves.first?.id; singleID = nil; confirmUndo = true
                            }
                        }
                    }.disabled(model.busy != nil)
                }
            }
            .alert(automationText("선택한 이동을 취소할까요?", "Undo selected moves?"), isPresented: $confirmUndo) {
                Button(automationText("돌아가기", "Go Back"), role: .cancel) {}
                Button(automationText("원래 위치로 이동", "Restore Original Locations")) {
                    if let undoID { model.undo(batchID: undoID, only: singleID) }
                }
            } message: { Text(automationText("변경되거나 이름이 겹친 파일은 건너뛰며 자동 분류가 꺼집니다.", "Changed or conflicting files will be skipped. Automatic sorting will turn off.")) }
        }
        Panel {
            HStack {
                Head(title: automationText("이동 미리보기", "Preview moves"))
                Badge(title: automationText("\(model.files.count)개", "\(model.files.count)"))
                Spacer()
                if !model.files.isEmpty {
                    Button(picked.isEmpty ? automationText("최대 100개 선택", "Select up to 100") : automationText("선택 해제", "Clear Selection")) {
                        picked = picked.isEmpty ? Set(model.files.prefix(100).map(\.id)) : []
                    }
                    Button(automationText("선택한 \(selected.count)개 이동", "Move \(selected.count) Selected")) { confirmMove = true }
                        .disabled(selected.isEmpty).buttonStyle(.borderedProminent)
                }
            }
            Note(text: automationText("최상위 파일만 종류별로 분류합니다. 최근 5분 이내에 수정된 파일, 링크, 숨김 파일과 이름이 충돌하는 파일은 제외합니다.", "Organize top-level files by type. Skip files modified in the last 5 minutes, links, hidden files and name conflicts."))
            if model.protectedCount > 0 {
                Badge(title: automationText("열려 있을 수 있는 파일 \(model.protectedCount)개 보호", "\(model.protectedCount) potentially open files protected"), color: .orange)
                Note(text: automationText("열린 문서와 실행 중인 편집기에서 상태를 확인할 수 없는 형식을 제외했습니다. 편집기를 연결하거나 종료하고 새로고침하세요.", "Open documents and files whose status cannot be verified are excluded. Connect or quit the editor, then refresh."))
            }
            if model.files.isEmpty {
                Empty(icon: "folder.badge.gearshape", title: model.filesChecked == nil ? automationText("폴더를 선택하면 이동 경로를 보여드립니다", "Choose a folder to preview destinations") : automationText("현재 분류할 파일이 없습니다", "Nothing to organize"),
                      hint: automationText("스크린샷, Word 문서, PowerPoint, 한글 문서, 설치 파일 등을 지원합니다.", "Supports screenshots, Word, PowerPoint, Hangul documents, installers and more."))
            } else {
                LazyVStack(alignment: .leading, spacing: 9) {
                    ForEach(model.files) { item in
                        Divider()
                        HStack(spacing: 10) {
                            Toggle(item.source.lastPathComponent, isOn: Binding(get: { picked.contains(item.id) }, set: { checked in
                                if checked { picked.insert(item.id) } else { picked.remove(item.id) }
                            })).labelsHidden().disabled(picked.count >= 100 && !picked.contains(item.id))
                            Text(item.source.lastPathComponent).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(bytes(item.bytes)).font(.caption).foregroundStyle(.secondary)
                            Image(systemName: "arrow.right").foregroundStyle(.tertiary)
                            Badge(title: item.category).frame(width: 114, alignment: .leading)
                            Reveal(url: item.source)
                        }.help(item.destination.path)
                    }
                }
            }
        }
        .onChange(of: model.files) { _, _ in picked.removeAll() }
        .alert(automationText("선택한 파일을 이동할까요?", "Move selected files?"), isPresented: $confirmMove) {
            Button(automationText("취소", "Cancel"), role: .cancel) {}
            Button(automationText("이동", "Move")) {
                let batch = selected
                picked.removeAll()
                model.run(automationText("파일 분류 중", "Organizing files")) { await model.moveFiles(batch, automatic: false) }
            }
        } message: { Text(automationText("\(selected.count)개 파일을 미리보기에 표시한 하위 폴더로 이동합니다. 이동한 파일의 기존 경로가 바뀝니다.", "Move \(selected.count) files to the subfolders shown in the preview. Their original paths will change.")) }
    }
}

struct SpaceView: View {
    @EnvironmentObject var model: AutomationModel
    @State private var removing: StorageItem?
    private struct CacheSelection: Identifiable {
        let id = UUID()
        let items: [StorageItem]
    }
    @State private var pendingCache: CacheSelection?
    var body: some View {
        Picker(automationText("검사 대상", "Scan scope"), selection: $model.storagePage) {
            Text(automationText("설치 파일", "Installers")).tag(0)
            Text(automationText("브라우저 캐시", "Browser cache")).tag(1)
            Text(automationText("장기 미사용 앱", "Rarely used apps")).tag(2)
        }.labelsHidden().pickerStyle(.segmented)
        switch model.storagePage {
        case 0: installers
        case 1: caches
        default: rare
        }
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "shield.lefthalf.filled").foregroundStyle(Color.aquaGreen)
            Note(text: automationText("파일은 휴지통으로만 이동합니다. 실제 저장 공간은 사용자가 휴지통을 비운 후 확보됩니다. 이 화면에서 휴지통을 비우지 않습니다.", "Files go to Trash. Space is reclaimed when you empty Trash. This screen never empties it."))
        }
    }

    private var installers: some View {
        Group {
            Panel {
                FolderControl(sort: false)
                Divider()
                HStack {
                    Text(automationText("보관 기간", "Minimum age")).fontWeight(.medium)
                    Picker(automationText("보관 기간", "Minimum age"), selection: $model.preferences.installerDays) {
                        ForEach([1, 7, 14, 30, 60, 90, 180], id: \.self) { Text(automationText("\($0)일 이상", "\($0) days or older")).tag($0) }
                    }.labelsHidden().frame(width: 160)
                    Spacer()
                    Button(automationText("다시 검사", "Scan Again")) { model.refresh() }.disabled(model.preferences.downloads == nil)
                }
                Note(text: automationText("선택한 폴더와 그 안의 ‘설치 파일’ 폴더에서 30분마다 DMG, PKG, MPKG를 찾습니다. 앱 이름과 설치 시점은 추정 근거이므로 실제 설치 여부를 확인하세요.", "Checks this folder and its “설치 파일” subfolder for DMG, PKG and MPKG files every 30 minutes. Verify installation yourself. Names and dates are only clues."))
            }.onChange(of: model.preferences.installerDays) { _, _ in
                model.installers = []
                model.installersChecked = nil
                model.refresh()
            }
            Panel {
                HStack {
                    Head(title: automationText("오래된 설치 파일", "Old installers"))
                    Badge(title: automationText("\(model.installers.count)개", "\(model.installers.count)"))
                }
                if model.installers.isEmpty {
                    Empty(icon: "shippingbox", title: model.installersChecked == nil ? automationText("검사할 폴더를 선택하세요", "Choose a folder to scan") : automationText("기준에 맞는 설치 파일이 없습니다", "No matching installers"),
                          hint: automationText("설치 근거가 부족하거나 사용 중인 파일은 삭제를 제한합니다.", "Items in use or without enough evidence of installation are protected."))
                } else {
                    LazyVStack(spacing: 12) {
                        ForEach(model.installers) { item in
                            Divider()
                            HStack(spacing: 11) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle).help(item.url.path)
                                    Note(text: item.detail + " · " + bytes(item.bytes))
                                    if !item.canTrash { Note(text: item.reason) }
                                }
                                Spacer()
                                Reveal(url: item.url)
                                if item.canTrash {
                                    Button(automationText("휴지통 이동…", "Move to Trash…")) { removing = item }
                                } else { Badge(title: automationText("보호", "Protected"), color: .secondary) }
                            }
                        }
                    }
                }
            }.alert(item: $removing) { item in
                Alert(title: Text(automationText("설치 완료를 확인하셨나요?", "Have you confirmed installation?")),
                      message: Text(automationText("\(displayPath(item.url))\n\(bytes(item.bytes)) · 설치 파일만 휴지통으로 이동합니다.", "\(displayPath(item.url))\n\(bytes(item.bytes)) · Only the installer will go to Trash.")),
                      primaryButton: .destructive(Text(automationText("휴지통으로 이동", "Move to Trash"))) { model.trash([item], cache: false) },
                      secondaryButton: .cancel(Text(automationText("취소", "Cancel"))))
            }
        }
    }

    private var caches: some View {
        Group {
            Panel {
                HStack(spacing: 13) {
                    Symbol(icon: "internaldrive", color: .aquaGreen)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(automationText("정리 가능한 캐시", "Eligible cache")).font(.callout).foregroundStyle(.secondary)
                        Text(model.cacheChecked == nil ? automationText("검사 전", "Not scanned") : bytes(model.cacheBytes))
                            .font(.system(size: 24, weight: .semibold, design: .rounded))
                    }
                    Spacer()
                    Picker(automationText("보관 기간", "Minimum age"), selection: $model.preferences.cacheDays) {
                        ForEach([7, 14, 30, 60, 90], id: \.self) { Text(automationText("\($0)일 이상", "\($0) days or older")).tag($0) }
                    }.labelsHidden().frame(width: 120)
                    Button(model.cacheChecked == nil ? automationText("캐시 검사", "Scan Cache") : automationText("다시 검사", "Scan Again")) { model.refresh() }
                    Button(automationText("모두 휴지통 이동…", "Move All to Trash…")) { pendingCache = CacheSelection(items: model.safeCaches) }
                        .buttonStyle(.borderedProminent).disabled(model.safeCaches.isEmpty)
                }
                Note(text: automationText("종료된 Chrome, Edge, Brave, Vivaldi, Firefox의 오래된 HTTP 캐시를 한 번에 최대 100개까지 정리합니다. 로그인 정보, 방문 기록, 시스템 캐시와 실행 중인 브라우저는 제외합니다.", "Review up to 100 old HTTP cache files from closed Chrome, Edge, Brave, Vivaldi and Firefox browsers. Logins, history, system caches and active browsers are excluded."))
            }
            .alert(item: $pendingCache) { selection in
                let total = bytes(selection.items.reduce(Int64(0)) { $0 + $1.bytes })
                return Alert(title: Text(automationText("캐시를 휴지통으로 이동할까요?", "Move caches to Trash?")),
                             message: Text(automationText("목록의 HTTP 캐시 \(selection.items.count)개(\(total))를 다시 확인한 뒤 이동합니다.", "Recheck and move \(selection.items.count) HTTP cache files (\(total)).")),
                             primaryButton: .destructive(Text(automationText("휴지통으로 이동", "Move to Trash"))) { model.trash(selection.items, cache: true) },
                             secondaryButton: .cancel(Text(automationText("취소", "Cancel"))))
            }
            .onChange(of: model.preferences.cacheDays) { _, _ in
                model.caches = []
                model.cacheChecked = nil
            }
            Panel {
                HStack {
                    Head(title: automationText("휴지통 이동 대상", "Selected for Trash"))
                    Badge(title: automationText("\(model.safeCaches.count)개", "\(model.safeCaches.count)"))
                }
                if model.safeCaches.isEmpty {
                    Empty(icon: "externaldrive", title: model.cacheChecked == nil ? automationText("캐시 검사를 실행하세요", "Scan for cache files") : automationText("현재 목록에 정리할 캐시가 없습니다", "No eligible cache files"),
                          hint: automationText("사용 중인 브라우저를 종료한 뒤 다시 검사할 수 있습니다.", "Quit active browsers and scan again."))
                } else {
                    LazyVStack(spacing: 10) {
                        ForEach(model.safeCaches) { item in
                            Divider()
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.detail)
                                    Note(text: item.url.lastPathComponent + " · " + item.modified.formatted(date: .abbreviated, time: .omitted))
                                }
                                Spacer()
                                Text(bytes(item.bytes)).monospacedDigit()
                                Reveal(url: item.url)
                            }
                        }
                    }
                }
            }
        }
    }

    private var rare: some View {
        Panel {
            HStack {
                Head(title: automationText("\(max(90, model.preferences.installerDays))일 이상 사용 기록이 없는 앱", "Apps with no recorded use for at least \(max(90, model.preferences.installerDays)) days"))
                Spacer()
                Button(automationText("다시 검사", "Scan Again")) { model.refresh() }
            }
            Note(text: automationText("Spotlight의 마지막 사용 날짜를 참고합니다. 누락되거나 부정확할 수 있어 Finder에서 확인만 지원합니다. 실행 중인 앱과 Apple 앱, 사용 기록이 없는 앱은 제외합니다.", "Spotlight dates may be incomplete or inaccurate. Review only in Finder. Running apps, Apple apps and apps with no usage data are excluded."))
            if model.rareApps.isEmpty {
                Empty(icon: "macwindow", title: model.appsChecked == nil ? automationText("검사를 기다리고 있습니다", "Waiting to scan") : automationText("표시할 앱이 없습니다", "No apps to show"),
                      hint: automationText("응용 프로그램 폴더의 앱을 확인합니다.", "Checks the Applications folder."))
            } else {
                ForEach(model.rareApps) { app in
                    Divider()
                    HStack {
                        Text(app.id.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(app.lastUsed, style: .date).foregroundStyle(.secondary)
                        Reveal(url: app.id)
                    }
                }
            }
        }
    }
}
