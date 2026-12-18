import Foundation

/// The short lines shown in place of alerts.
struct NoticeText {
    let language: LightboxResolvedLanguage

    init(_ language: LightboxLanguage) {
        self.language = language.resolved
    }

    private func pick(_ en: String, _ hans: String, _ hant: String, _ ja: String) -> String {
        switch language {
        case .english: en
        case .simplifiedChinese: hans
        case .traditionalChinese: hant
        case .japanese: ja
        }
    }

    func undoFailed(_ name: String) -> String {
        if name.isEmpty { return pick("Couldn’t undo", "无法撤销", "無法復原", "取り消せません") }
        return pick("Couldn’t undo: \(name)", "无法撤销：\(name)", "無法復原：\(name)", "取り消せません：\(name)")
    }

    func redoFailed(_ name: String) -> String {
        if name.isEmpty { return pick("Couldn’t redo", "无法重做", "無法重做", "やり直せません") }
        return pick("Couldn’t redo: \(name)", "无法重做：\(name)", "無法重做：\(name)", "やり直せません：\(name)")
    }

    func folderNotEmpty(_ name: String) -> String {
        pick("Folder not empty: \(name)", "文件夹非空：\(name)", "資料夾非空：\(name)", "フォルダが空ではありません：\(name)")
    }

    func putBackFailed(_ name: String) -> String {
        pick("Couldn’t put back: \(name)", "无法放回：\(name)", "無法放回：\(name)", "戻せません：\(name)")
    }

    func openFailed(_ name: String) -> String {
        pick("Couldn’t open: \(name)", "无法打开：\(name)", "無法開啟：\(name)", "開けません：\(name)")
    }

    var trashFailed: String {
        pick("Couldn’t move to Trash", "无法移到废纸篓", "無法移到垃圾桶", "ゴミ箱に移せません")
    }
    var tagFailed: String {
        pick("Couldn’t change tags", "无法更改标签", "無法更改標籤", "タグを変更できません")
    }
    var restoreRenamesFailed: String {
        pick("Couldn’t restore", "无法还原", "無法還原", "復元できません")
    }
    var upToDate: String { pick("Up to date", "已是最新", "已是最新", "最新です") }
    var updateCheckFailed: String {
        pick("Couldn’t check for updates", "无法检查更新", "無法檢查更新", "アップデートを確認できません")
    }
    var install: String { pick("Install", "安装", "安裝", "インストール") }
    var folderUnavailable: String { pick("Unavailable", "无法使用", "無法使用", "使用できません") }
}
