import AppKit
import ClipStageCore
import ClipStageKit
import ClipStageStore

extension MainPanel: NSMenuDelegate {
  private struct SmartMenuAction {
    let action: SmartTextAction
    let copy: Bool
  }

  private var plainTextSelection: ClipRow? {
    let selected = selectedHistory
    guard selected.count == 1, let row = selected.first,
          PasteboardWriter.SelectionKind(row.kind) == .text, row.text != nil else { return nil }
    return row
  }

  package func menuNeedsUpdate(_ menu: NSMenu) {
    menu.items.first(where: { $0.identifier?.rawValue == "history.smartActions" })?.isHidden = plainTextSelection == nil
    menu.items.first(where: { $0.action == #selector(saveSelectedPNG) })?.isHidden =
      selectedHistory.count != 1 || current?.kind != "image"
  }

  func addHistoryActions(to menu: NSMenu) {
    let smart = NSMenuItem(title: L("智能动作"), action: nil, keyEquivalent: "")
    smart.identifier = .init("history.smartActions")
    let submenu = NSMenu()
    let actions: [(SmartTextAction, String)] = [
      (.formatJSON, "格式化 JSON"), (.trim, "去除首尾空白"), (.uppercase, "转为大写"), (.lowercase, "转为小写"),
    ]
    for copy in [true, false] {
      if !copy { submenu.addItem(.separator()) }
      let heading = NSMenuItem(title: L(copy ? "复制结果" : "存为新条目"), action: nil, keyEquivalent: "")
      submenu.addItem(heading)
      for (action, title) in actions {
        let item = submenu.addItem(withTitle: L(title), action: #selector(performSmartAction(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = SmartMenuAction(action: action, copy: copy)
      }
    }
    smart.submenu = submenu
    menu.insertItem(smart, at: 1)
    let save = NSMenuItem(title: L("另存为 PNG…"), action: #selector(saveSelectedPNG), keyEquivalent: "")
    save.target = self
    menu.insertItem(save, at: 2)
    menu.delegate = self
  }

  @objc private func performSmartAction(_ item: NSMenuItem) {
    guard let choice = item.representedObject as? SmartMenuAction else { return }
    do { try runSmartAction(choice.action, copy: choice.copy) }
    catch SmartTextAction.Failure.invalidJSONContainer {
      toast.show(L("请输入有效的 JSON 对象或数组"), near: self)
    } catch SmartTextAction.Failure.formattedJSONTooLarge {
      toast.show(L("格式化结果超过 50 MiB，请缩小 JSON 后重试"), near: self)
    } catch is StorageRejection {
      toast.show(L("存储空间不足或条目过大，请先取消旧标记或调整存储设置"), near: self)
    } catch { report(error) }
  }

  func runSmartAction(_ action: SmartTextAction, copy: Bool) throws {
    guard let row = plainTextSelection, let input = row.text else { return }
    let output = try action.apply(to: input)
    let assets = [(NSPasteboard.PasteboardType.string.rawValue, Data(output.utf8))]
    if copy {
      guard PasteboardWriter.write(assets, to: poller.board) else { throw CocoaError(.fileWriteUnknown) }
      toast.show(L("已复制"), near: self)
    } else {
      let payload = ClipPayload(kind: "text", text: output, assets: assets)
      // An explicit new item preserves the original even when the output normalizes identically.
      let saved = try store.ingest(kind: "text", title: payload.title.isEmpty ? L("智能动作结果") : payload.title,
                                   preview: String(output.prefix(500)), text: output, assets: assets,
                                   fingerprint: "action-" + UUID().uuidString, sourceBundle: nil,
                                   contentHash: payload.contentHash, smart: false)
      maintain()
      reload()
      if let index = list.rows.firstIndex(where: { $0.id == saved.id }) { list.select(index) }
      toast.show(L("已存为新条目"), near: self)
    }
  }

  @objc func saveSelectedPNG() {
    guard selectedHistory.count == 1, let row = current, row.kind == "image" else { return }
    do { try pngSave(PNGFileSave.data(from: store.assets(for: row.id)), self) }
    catch { report(error) }
  }
}
