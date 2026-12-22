// voice-input の確認ダイアログ。録音を始めたときに開き、認識結果を直してから貼り付けるために使う。
// VOICE_INPUT_DIALOG_STATE（{"phase": ..., "text": ...}）を見張って表示を切り替える。
//   recording: 録音中。Ctrl+Enter で VOICE_INPUT_SELF（voice-input）を起動して録音を止める
//   transcribing: 文字起こし中
//   editing: text を編集する。Enter は改行、Ctrl+Enter で送信。Emacs の基本的なキーバインドが使える
//   closed: voice-input が失敗したので、やめたものとして閉じる
// Esc はいつでも何も貼らずにやめる。
// 送信したら VOICE_INPUT_DIALOG_OUT に書いて終わる。やめたとき（全部消して送信したときも）は
// VOICE_INPUT_DIALOG_CANCEL を作って終わる。どちらもなければ、起動か保存に失敗している。
import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland

ShellRoot {
    id: root

    readonly property string statePath: Quickshell.env("VOICE_INPUT_DIALOG_STATE") || ""
    readonly property string selfPath: Quickshell.env("VOICE_INPUT_SELF") || "voice-input"
    readonly property string outPath: Quickshell.env("VOICE_INPUT_DIALOG_OUT") || ""
    readonly property string cancelPath: Quickshell.env("VOICE_INPUT_DIALOG_CANCEL") || ""

    // DMS のテーマに合わせる（cli-hud と同じ読み方）。読めない値は既定の色にする。
    // 開いている時間が短いので、表示前に読み込みを済ませて色のちらつきを防ぐ
    readonly property string home: Quickshell.env("HOME")
    readonly property var dmsSettings: parseJson(settingsFile.text()) || ({})
    readonly property bool dmsLight: parseJson(sessionFile.text())?.isLightMode === true
    readonly property string dmsThemeFile: {
        const file = dmsSettings.currentThemeName === "custom" ? (dmsSettings.customThemeFile || "") : ""
        return file.startsWith("~") ? home + file.slice(1) : file
    }
    readonly property var themeColors: {
        const mode = dmsLight ? "light" : "dark"
        const custom = dmsThemeFile ? parseJson(customThemeFile.text()) : null
        if (custom)
            return custom[mode] || custom.dark || custom
        const dynamic = dmsSettings.currentThemeName === "dynamic" ? parseJson(dynamicColorsFile.text())?.colors?.[mode] : null
        if (!dynamic)
            return ({})
        return {
            surfaceContainer: dynamic.surface_container,
            surfaceText: dynamic.on_surface,
            surfaceVariantText: dynamic.on_surface_variant,
            primary: dynamic.primary
        }
    }
    readonly property color background: Qt.alpha(themeColors.surfaceContainer || "#1e1e2e", 0.97)
    readonly property color foreground: themeColors.surfaceText || "#cdd6f4"
    readonly property color muted: themeColors.surfaceVariantText || "#bac2de"
    readonly property color accent: themeColors.primary || "#89b4fa"

    function parseJson(text) {
        try {
            return JSON.parse(text)
        } catch (e) {
            return null
        }
    }

    FileView {
        id: settingsFile
        path: root.home + "/.config/DankMaterialShell/settings.json"
        blockLoading: true
        printErrors: false
    }

    FileView {
        id: sessionFile
        path: root.home + "/.local/state/DankMaterialShell/session.json"
        blockLoading: true
        printErrors: false
    }

    FileView {
        id: customThemeFile
        path: root.dmsThemeFile
        blockLoading: true
        printErrors: false
    }

    FileView {
        id: dynamicColorsFile
        path: root.home + "/.cache/DankMaterialShell/dms-colors.json"
        blockLoading: true
        printErrors: false
    }

    property string phase: "recording"
    property string modelName: ""
    // Ctrl+Enter で録音を止めに行った後。二度押しで録音をもう一度始めないようにする
    property bool stopping: false
    property int recordingSeconds: 0

    FileView {
        id: stateFile
        path: root.statePath
        blockLoading: true
        watchChanges: true
        onFileChanged: reload()
        onLoaded: root.applyState(root.parseJson(text()))
    }

    function applyState(state) {
        if (!state)
            return
        modelName = state.model || ""
        if (state.phase === phase)
            return
        phase = state.phase
        if (phase === "editing") {
            editor.text = (state.text || "").replace(/\n$/, "")
            editor.cursorPosition = editor.length
        } else if (phase === "closed") {
            finish("")
        }
    }

    Timer {
        interval: 1000
        repeat: true
        running: root.phase === "recording"
        onTriggered: root.recordingSeconds++
    }

    FileView {
        id: output
        path: root.outPath
        preload: false
        onSaved: Qt.quit()
        onSaveFailed: Qt.exit(1)
    }

    FileView {
        id: cancelled
        path: root.cancelPath
        preload: false
        onSaved: Qt.quit()
        onSaveFailed: Qt.exit(1)
    }

    // FileView は中身が変わらない書き込み（空文字など）を省いて onSaved を出さないので、空では書かない。
    // それでも閉じられなかったときのために、1秒後に必ず終わる
    function finish(textToSubmit) {
        if (textToSubmit === "")
            cancelled.setText("cancel\n")
        else
            output.setText(textToSubmit)
        exitTimer.start()
    }

    Timer {
        id: exitTimer
        interval: 1000
        onTriggered: Qt.exit(1)
    }

    PanelWindow {
        id: window

        screen: Quickshell.screens.find(s => s.name === Hyprland.focusedMonitor?.name) ?? Quickshell.screens[0]
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive
        WlrLayershell.namespace: "voice-input-dialog"
        exclusionMode: ExclusionMode.Ignore
        color: "transparent"
        implicitWidth: 760
        implicitHeight: 300

        Rectangle {
            anchors.fill: parent
            radius: 12
            color: root.background
            border.color: root.accent
            border.width: 2

            Column {
                anchors.fill: parent
                anchors.margins: 16
                spacing: 10

                Text {
                    text: {
                        const model = root.modelName ? " [" + root.modelName + "]" : ""
                        if (root.phase === "recording") {
                            const time = Math.floor(root.recordingSeconds / 60) + ":" + String(root.recordingSeconds % 60).padStart(2, "0")
                            return root.stopping ? "音声入力: 録音を止めています…"
                                : "● 音声入力: 録音中 " + time + model + "（SUPER + H か Ctrl+Enter で止める、Esc でやめる）"
                        }
                        if (root.phase === "transcribing")
                            return "音声入力: 文字起こし中…" + model + "（Esc でやめる）"
                        return "音声入力" + model + ": 直してから Ctrl+Enter で貼り付け（Enter は改行、Esc でやめる）"
                    }
                    color: root.phase === "recording" && !root.stopping ? root.accent : root.muted
                    font.pixelSize: 13
                }

                ScrollView {
                    width: parent.width
                    height: parent.height - 33

                    TextArea {
                        id: editor

                        // Emacs のマーク。-1 ならマークなし
                        property int mark: -1
                        // C-n / C-p を続けたときに保つ横位置
                        property real goalX: -1
                        property string killBuffer: ""

                        readOnly: root.phase !== "editing"
                        placeholderText: root.phase === "recording" ? "話してください" : ""
                        placeholderTextColor: root.muted
                        wrapMode: TextEdit.Wrap
                        color: root.foreground
                        selectionColor: Qt.alpha(root.accent, 0.35)
                        selectedTextColor: root.foreground
                        palette.text: root.foreground
                        font.pixelSize: 18
                        focus: true
                        background: null
                        Component.onCompleted: {
                            forceActiveFocus()
                            cursorPosition = length
                        }

                        // マークがあれば、マークから pos までを選択する
                        function go(pos) {
                            pos = Math.max(0, Math.min(length, pos))
                            if (mark >= 0) {
                                cursorPosition = mark
                                moveCursorSelection(pos, TextEdit.SelectCharacters)
                            } else {
                                cursorPosition = pos
                            }
                        }

                        function clearMark() {
                            if (mark >= 0) {
                                const pos = cursorPosition
                                deselect()
                                cursorPosition = pos
                                mark = -1
                            }
                        }

                        function lineStart(pos) {
                            return text.lastIndexOf("\n", pos - 1) + 1
                        }

                        function lineEnd(pos) {
                            const i = text.indexOf("\n", pos)
                            return i < 0 ? length : i
                        }

                        // 表示上の次の行・前の行へ動く（折り返しも1行として数える）
                        function lineMove(direction) {
                            const r = positionToRectangle(cursorPosition)
                            if (goalX < 0)
                                goalX = r.x
                            const y = direction > 0 ? r.y + r.height * 1.5 : r.y - r.height * 0.5
                            if (y < 0)
                                return 0
                            if (y > contentHeight)
                                return length
                            return positionAt(goalX, y)
                        }

                        // 単語の区切りは文字の種類が変わるところ。0 は空白・記号
                        function charClass(c) {
                            if (/[\s\p{P}\p{S}]/u.test(c)) return 0
                            if (/\p{Script=Hiragana}/u.test(c)) return 1
                            if (/[\p{Script=Katakana}ー]/u.test(c)) return 2
                            if (/\p{Script=Han}/u.test(c)) return 3
                            return 4
                        }

                        function wordForward(pos) {
                            while (pos < length && charClass(text[pos]) === 0) pos++
                            const c = pos < length ? charClass(text[pos]) : 0
                            while (pos < length && charClass(text[pos]) === c) pos++
                            return pos
                        }

                        function wordBackward(pos) {
                            while (pos > 0 && charClass(text[pos - 1]) === 0) pos--
                            const c = pos > 0 ? charClass(text[pos - 1]) : 0
                            while (pos > 0 && charClass(text[pos - 1]) === c) pos--
                            return pos
                        }

                        function kill(start, end) {
                            if (start === end) return
                            const from = Math.min(start, end)
                            const to = Math.max(start, end)
                            killBuffer = text.slice(from, to)
                            clearMark()
                            remove(from, to)
                            cursorPosition = from
                        }

                        function emacsKey(event) {
                            const ctrl = event.modifiers & Qt.ControlModifier
                            const alt = event.modifiers & Qt.AltModifier
                            const pos = cursorPosition
                            const key = event.key
                            if (ctrl && !alt) {
                                switch (key) {
                                case Qt.Key_F: go(pos + 1); return true
                                case Qt.Key_B: go(pos - 1); return true
                                case Qt.Key_N: go(lineMove(1)); return "keepGoal"
                                case Qt.Key_P: go(lineMove(-1)); return "keepGoal"
                                case Qt.Key_A: go(lineStart(pos)); return true
                                case Qt.Key_E: go(lineEnd(pos)); return true
                                case Qt.Key_D: clearMark(); remove(pos, Math.min(length, pos + 1)); return true
                                case Qt.Key_H: clearMark(); if (pos > 0) remove(pos - 1, pos); return true
                                case Qt.Key_K: {
                                    const end = lineEnd(pos)
                                    kill(pos, end === pos ? Math.min(length, pos + 1) : end)
                                    return true
                                }
                                case Qt.Key_W:
                                    if (mark >= 0) kill(mark, pos)
                                    return true
                                case Qt.Key_Y:
                                    clearMark()
                                    if (killBuffer !== "") insert(cursorPosition, killBuffer)
                                    else paste()
                                    return true
                                case Qt.Key_Space:
                                case Qt.Key_At:
                                    mark = pos
                                    return true
                                case Qt.Key_G: clearMark(); return true
                                case Qt.Key_J: clearMark(); insert(cursorPosition, "\n"); return true
                                case Qt.Key_Slash:
                                case Qt.Key_Underscore:
                                    clearMark(); undo(); return true
                                }
                            } else if (alt && !ctrl) {
                                switch (key) {
                                case Qt.Key_F: go(wordForward(pos)); return true
                                case Qt.Key_B: go(wordBackward(pos)); return true
                                case Qt.Key_D: kill(pos, wordForward(pos)); return true
                                case Qt.Key_Backspace: kill(wordBackward(pos), pos); return true
                                case Qt.Key_Less: go(0); return true
                                case Qt.Key_Greater: go(length); return true
                                case Qt.Key_W:
                                    if (mark >= 0) {
                                        killBuffer = text.slice(Math.min(mark, pos), Math.max(mark, pos))
                                        clearMark()
                                    }
                                    return true
                                }
                            }
                            return false
                        }

                        Keys.onPressed: event => {
                            // SKK の変換中はキーを横取りしない（Esc で変換をやめたつもりが、ダイアログごと閉じないように）
                            if (preeditText !== "")
                                return
                            if ((event.key === Qt.Key_Return || event.key === Qt.Key_Enter)
                                    && (event.modifiers & Qt.ControlModifier)) {
                                if (root.phase === "editing") {
                                    root.finish(text)
                                } else if (root.phase === "recording" && !root.stopping) {
                                    root.stopping = true
                                    // ダイアログが閉じても止まらないように切り離して起動する
                                    Quickshell.execDetached([root.selfPath])
                                }
                                event.accepted = true
                                return
                            }
                            if (event.key === Qt.Key_Escape) {
                                root.finish("")
                                event.accepted = true
                                return
                            }
                            if (root.phase !== "editing") {
                                event.accepted = true
                                return
                            }
                            const handled = emacsKey(event)
                            if (handled !== "keepGoal")
                                goalX = -1
                            if (handled) {
                                event.accepted = true
                            } else if (mark >= 0 && event.text !== "") {
                                // 選択中に文字を打っても、選択範囲を消さない（Emacs と同じ）
                                clearMark()
                            }
                        }
                    }
                }
            }
        }
    }
}
