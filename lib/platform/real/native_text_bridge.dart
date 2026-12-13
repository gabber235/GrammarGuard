import "dart:io";

import "package:flutter/services.dart";
import "package:grammar_guard/platform/ports.dart";

/// Talks to the runner code on each OS over one method channel:
/// frontmostApp, copySelection, pasteInto, and on Linux waylandSelection and
/// clipboard.
class NativeTextBridge implements TextBridge {
  const NativeTextBridge(this._channel);

  final MethodChannel _channel;

  @override
  Future<Captured> capture() async {
    final source = await _frontmostApp();
    // GrammarGuard itself in front, or Wayland, which names no app.
    if (source == null) return _waylandSelection();
    final String? selected;
    try {
      selected = await _channel.invokeMethod<String>("copySelection");
    } on PlatformException catch (error) {
      return (await _clipboard(source)).copyWith(fallbackReason: error.message);
    }
    if (selected == null || selected.trim().isEmpty) return _clipboard(source);
    return Captured(text: selected, via: CaptureMethod.selection, source: source);
  }

  @override
  Future<Captured> captureClipboard() => _clipboard(null);

  @override
  Future<Delivery> deliver(String text, Captured from, {required DeliveryMode mode, String? html}) async {
    final source = from.source;
    if (from.via == CaptureMethod.selection && mode != DeliveryMode.copy) {
      try {
        final pasted = await _channel.invokeMethod<bool>("pasteInto", {
          "pid": source?.processId ?? 0,
          "text": text,
          // Rich paste puts HTML next to the plain text; apps that read
          // HTML (Mail, Word, Docs) use it, the rest use the text.
          if (mode == DeliveryMode.pasteRich && html != null) "html": html,
        });
        if (pasted ?? false) return const Delivery.pasted();
      } on PlatformException catch (error) {
        await Clipboard.setData(ClipboardData(text: text));
        return Delivery.copied(error.message);
      }
    }
    await Clipboard.setData(ClipboardData(text: text));
    return switch ((from.via, mode)) {
      (_, DeliveryMode.copy) => const Delivery.copied(),
      (CaptureMethod.clipboard, _) => Delivery.copied(from.fallbackReason),
      _ => Delivery.copied("${source?.name ?? "The app"} could not be pasted into."),
    };
  }

  Future<SourceApp?> _frontmostApp() async {
    final app = await _channel.invokeMapMethod<String, Object?>("frontmostApp");
    if (app == null) return null;
    return SourceApp(
      id: (app["id"]! as String).toLowerCase(),
      name: app["name"]! as String,
      processId: app["pid"]! as int,
      windowTitle: app["title"] as String?,
      url: app["url"] is String ? Uri.tryParse(app["url"]! as String) : null,
    );
  }

  /// Wayland names no app, but the runner can still read its selection.
  /// X11 answers null: copySelection covers it.
  Future<Captured> _waylandSelection() async {
    if (!Platform.isLinux) return captureClipboard();
    final selected = await _channel.invokeMethod<String>("waylandSelection");
    if (selected == null || selected.trim().isEmpty) return captureClipboard();
    return Captured(text: selected, via: CaptureMethod.selection);
  }

  Future<Captured> _clipboard(SourceApp? source) async {
    // Flutter's clipboard on Wayland reads nothing while the window lacks
    // focus, as from the tray. The runner reads it without; null on X11 and
    // where the compositor cannot.
    final native = Platform.isLinux ? await _channel.invokeMethod<String>("clipboard") : null;
    final text = native ?? (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? "";
    return Captured(text: text, via: CaptureMethod.clipboard, source: source);
  }
}
