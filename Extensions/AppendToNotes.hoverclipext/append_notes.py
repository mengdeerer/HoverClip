#!/usr/bin/env python3
"""Save either pure text OR pure screenshot to separate Apple Notes safely (never mixed)."""

from __future__ import annotations

import atexit
import base64
import ctypes
import datetime as dt
import html
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time

_ACTIVE_PROCS: list[subprocess.Popen[str] | subprocess.Popen[bytes]] = []
_TEMP_PATHS: list[str] = []


def _cleanup_resources() -> None:
    for proc in list(_ACTIVE_PROCS):
        try:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=0.5)
                except subprocess.TimeoutExpired:
                    proc.kill()
        except Exception:
            pass
    _ACTIVE_PROCS.clear()

    for path in list(_TEMP_PATHS):
        try:
            if os.path.isdir(path):
                shutil.rmtree(path, ignore_errors=True)
            elif os.path.exists(path):
                os.remove(path)
        except OSError:
            pass
    _TEMP_PATHS.clear()


def _install_signal_handlers() -> None:
    atexit.register(_cleanup_resources)

    def _on_signal(signum: int, _frame: object) -> None:
        _cleanup_resources()
        raise SystemExit(128 + signum)

    for sig in (signal.SIGTERM, signal.SIGINT):
        try:
            signal.signal(sig, _on_signal)
        except Exception:
            pass


def _run_managed(
    cmd: list[str],
    *,
    input_data: str | None = None,
    text: bool = True,
    timeout: float = 10.0,
) -> tuple[int, str, str]:
    proc = subprocess.Popen(
        cmd,
        stdin=subprocess.PIPE if input_data is not None else subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=text,
        encoding="utf-8" if text else None,
    )
    _ACTIVE_PROCS.append(proc)
    try:
        out, err = proc.communicate(input=input_data, timeout=max(0.2, timeout))
        if text:
            return proc.returncode, out or "", err or ""
        return proc.returncode, (out or b"").decode("utf-8", "ignore"), (err or b"").decode("utf-8", "ignore")
    except subprocess.TimeoutExpired:
        try:
            proc.terminate()
            proc.wait(timeout=0.5)
        except Exception:
            try:
                proc.kill()
            except Exception:
                pass
        raise
    finally:
        if proc in _ACTIVE_PROCS:
            _ACTIVE_PROCS.remove(proc)


WINDOW_ID_JXA = r"""
ObjC.import("AppKit");
ObjC.import("CoreGraphics");

function findWindowId(bundleId) {
  if (!bundleId) return "";
  const apps = $.NSRunningApplication.runningApplicationsWithBundleIdentifier($(bundleId));
  if (!apps || Number(apps.count) === 0) return "";
  const pids = new Set();
  const appCount = Number(apps.count);
  for (let a = 0; a < appCount; a++) {
    const pid = Number(apps.objectAtIndex(a).processIdentifier);
    if (pid > 0) pids.add(pid);
  }
  if (pids.size === 0) return "";
  const opts = $.kCGWindowListOptionOnScreenOnly | $.kCGWindowListExcludeDesktopElements;
  const list = ObjC.castRefToObject($.CGWindowListCopyWindowInfo(opts, 0));
  if (!list || list.isNil()) return "";
  const n = Number(list.count);
  for (let i = 0; i < n; i++) {
    const win = list.objectAtIndex(i);
    const ownerPid = Number(ObjC.unwrap(win.objectForKey($("kCGWindowOwnerPID"))));
    const layer = Number(ObjC.unwrap(win.objectForKey($("kCGWindowLayer"))));
    if (pids.has(ownerPid) && layer === 0) {
      const bounds = ObjC.unwrap(win.objectForKey($("kCGWindowBounds")));
      const h = bounds ? Number(ObjC.unwrap(bounds.Height)) : 0;
      const w = bounds ? Number(ObjC.unwrap(bounds.Width)) : 0;
      if (h >= 100 && w >= 100) {
        const num = ObjC.unwrap(win.objectForKey($("kCGWindowNumber")));
        if (num !== null && num !== undefined) return String(Number(num));
      }
    }
  }
  return "";
}

function run(argv) {
  return findWindowId(argv[0] || "");
}
"""

TEXT_APPLESCRIPT = r"""
on readUtf8File(filePath)
    set fRef to POSIX file filePath
    if (get eof fRef) is 0 then return ""
    return read fRef as «class utf8»
end readUtf8File

on appendBeforeBodyClose(existingHtml, additionHtml)
    ignoring case
        set closePos to offset of "</body>" in existingHtml
    end ignoring
    if closePos > 1 then
        return (text 1 thru (closePos - 1) of existingHtml) & additionHtml & (text closePos thru -1 of existingHtml)
    else if closePos = 1 then
        return additionHtml & existingHtml
    end if
    return existingHtml & additionHtml
end appendBeforeBodyClose

on hasUnsafeRichHtml(existingHtml)
    set fragileTokens to {"<object", "<img", "<table", "<ul", "<ol", "<input", "<iframe", "<audio", "<video", "<svg", "<a ", "<a>", "<h1", "<h2", "<h3", "<h4", "<h5", "<h6", "<blockquote", "<pre", "<code", "<hr", "<style", "<script", "<form", "<canvas", "<embed", "<applet", "apple-checklist", "attachment"}
    ignoring case
        repeat with tok in fragileTokens
            if (offset of (contents of tok) in existingHtml) > 0 then
                return true
            end if
        end repeat
    end ignoring
    return false
end hasUnsafeRichHtml

on resolveTargetAccount()
    tell application "Notes"
        try
            return default account
        on error
            if (count of accounts) is 1 then
                return account 1
            end if
            error "无法确定默认备忘录账户，请先打开备忘录检查默认账户设置"
        end try
    end tell
end resolveTargetAccount

on openNoteSafely(targetNote, baseStatus)
    tell application "Notes"
        try
            show targetNote
            activate
            return baseStatus
        on error
            return baseStatus & "（打开备忘录窗口失败）"
        end try
    end tell
end openNoteSafely

on run argv
    set tmpDir to item 1 of argv
    set opMode to my readUtf8File(tmpDir & "/op_mode.txt")
    set folderName to my readUtf8File(tmpDir & "/folder_name.txt")
    set noteTitle to my readUtf8File(tmpDir & "/note_title.txt")
    set fallbackTitle to my readUtf8File(tmpDir & "/fallback_title.txt")
    set openAfter to my readUtf8File(tmpDir & "/open_after.txt")
    set appendHtml to my readUtf8File(tmpDir & "/append.html")
    set createBody to my readUtf8File(tmpDir & "/create.html")
    set fallbackBody to my readUtf8File(tmpDir & "/fallback.html")

    tell application "Notes"
        set targetAccount to my resolveTargetAccount()
        if folderName is "" then
            set targetFolder to default folder of targetAccount
        else
            if exists (folder folderName of targetAccount) then
                set targetFolder to folder folderName of targetAccount
            else
                set targetFolder to make new folder at targetAccount with properties {name:folderName}
            end if
        end if

        set targetNote to missing value
        set statusMsg to ""

        if opMode is "new" then
            set targetNote to make new note at targetFolder with properties {body:createBody}
            set statusMsg to "已新建文字备忘录"
        else
            set matches to (notes of targetFolder whose name is noteTitle)
            set matchCount to count of matches

            if matchCount = 0 then
                set targetNote to make new note at targetFolder with properties {body:createBody}
                set statusMsg to "已新建「" & noteTitle & "」"
            else
                set unlockedNotes to {}
                set lockedOrUnreadable to 0
                repeat with candidate in matches
                    try
                        if (password protected of candidate) is false then
                            set end of unlockedNotes to candidate
                        else
                            set lockedOrUnreadable to lockedOrUnreadable + 1
                        end if
                    on error
                        set lockedOrUnreadable to lockedOrUnreadable + 1
                    end try
                end repeat

                if (count of unlockedNotes) = 0 then
                    set targetNote to make new note at targetFolder with properties {body:fallbackBody}
                    set statusMsg to "同名「" & noteTitle & "」已锁定，已另建「" & fallbackTitle & "」"
                else if (count of unlockedNotes) > 1 or lockedOrUnreadable > 0 then
                    set targetNote to make new note at targetFolder with properties {body:fallbackBody}
                    set statusMsg to "存在多条同名「" & noteTitle & "」，已另建「" & fallbackTitle & "」避免误写"
                else
                    set targetNote to item 1 of unlockedNotes
                    set canRewrite to true
                    try
                        if (count of attachments of targetNote) > 0 then set canRewrite to false
                        if (shared of targetNote) is true then set canRewrite to false
                        set modBefore to modification date of targetNote
                        set existingBody to body of targetNote
                        if my hasUnsafeRichHtml(existingBody) then set canRewrite to false
                    on error
                        set canRewrite to false
                    end try

                    if canRewrite is false then
                        set targetNote to make new note at targetFolder with properties {body:fallbackBody}
                        set statusMsg to "已另建「" & fallbackTitle & "」（原笔记含附件/富文本/链接/共享已保护）"
                    else
                        set updatedBody to my appendBeforeBodyClose(existingBody, appendHtml)
                        set modNow to modification date of targetNote
                        if modNow is not modBefore then
                            set targetNote to make new note at targetFolder with properties {body:fallbackBody}
                            set statusMsg to "已另建「" & fallbackTitle & "」（原笔记刚被修改已保护）"
                        else
                            set body of targetNote to updatedBody
                            set statusMsg to "已追加到「" & noteTitle & "」"
                        end if
                    end if
                end if
            end if
        end if

        if openAfter is "1" then
            set statusMsg to my openNoteSafely(targetNote, statusMsg)
        end if

        return statusMsg
    end tell
end run
"""

SCREENSHOT_APPLESCRIPT = r"""
on readUtf8File(filePath)
    set fRef to POSIX file filePath
    if (get eof fRef) is 0 then return ""
    return read fRef as «class utf8»
end readUtf8File

on resolveTargetAccount()
    tell application "Notes"
        try
            return default account
        on error
            if (count of accounts) is 1 then
                return account 1
            end if
            error "无法确定默认备忘录账户，请先打开备忘录检查默认账户设置"
        end try
    end tell
end resolveTargetAccount

on openNoteSafely(targetNote, baseStatus)
    tell application "Notes"
        try
            show targetNote
            activate
            return baseStatus
        on error
            return baseStatus & "（打开备忘录窗口失败）"
        end try
    end tell
end openNoteSafely

on run argv
    set tmpDir to item 1 of argv
    set opMode to my readUtf8File(tmpDir & "/op_mode.txt")
    set folderName to my readUtf8File(tmpDir & "/folder_name.txt")
    set noteTitle to my readUtf8File(tmpDir & "/note_title.txt")
    set fallbackTitle to my readUtf8File(tmpDir & "/fallback_title.txt")
    set openAfter to my readUtf8File(tmpDir & "/open_after.txt")
    set createBody to my readUtf8File(tmpDir & "/create.html")
    set fallbackBody to my readUtf8File(tmpDir & "/fallback.html")
    set imgPath to my readUtf8File(tmpDir & "/image_path.txt")

    -- Coerce POSIX file outside Notes tell block so macOS passes sandbox bookmark cleanly
    set imgFileRef to (POSIX file imgPath) as alias

    tell application "Notes"
        set targetAccount to my resolveTargetAccount()
        if folderName is "" then
            set targetFolder to default folder of targetAccount
        else
            if exists (folder folderName of targetAccount) then
                set targetFolder to folder folderName of targetAccount
            else
                set targetFolder to make new folder at targetAccount with properties {name:folderName}
            end if
        end if

        set targetNote to missing value
        set statusMsg to ""

        if opMode is "new" then
            set targetNote to make new note at targetFolder with properties {body:createBody}
            set statusMsg to "已新建截屏备忘录"
        else
            set matches to (notes of targetFolder whose name is noteTitle)
            set matchCount to count of matches

            if matchCount = 0 then
                set targetNote to make new note at targetFolder with properties {body:createBody}
                set statusMsg to "已新建截屏「" & noteTitle & "」"
            else
                set unlockedNotes to {}
                set lockedOrUnreadable to 0
                repeat with candidate in matches
                    try
                        if (password protected of candidate) is false then
                            set end of unlockedNotes to candidate
                        else
                            set lockedOrUnreadable to lockedOrUnreadable + 1
                        end if
                    on error
                        set lockedOrUnreadable to lockedOrUnreadable + 1
                    end try
                end repeat

                if (count of unlockedNotes) = 0 then
                    set targetNote to make new note at targetFolder with properties {body:fallbackBody}
                    set statusMsg to "同名「" & noteTitle & "」已锁定，已另建「" & fallbackTitle & "」"
                else if (count of unlockedNotes) > 1 or lockedOrUnreadable > 0 then
                    set targetNote to make new note at targetFolder with properties {body:fallbackBody}
                    set statusMsg to "存在多条同名「" & noteTitle & "」，已另建「" & fallbackTitle & "」避免误写"
                else
                    set targetNote to item 1 of unlockedNotes
                    set isSharedNote to true
                    try
                        set isSharedNote to (shared of targetNote)
                    on error
                        set isSharedNote to true
                    end try

                    if isSharedNote is true then
                        set targetNote to make new note at targetFolder with properties {body:fallbackBody}
                        set statusMsg to "已另建截屏「" & fallbackTitle & "」（共享笔记已保护）"
                    else
                        -- Append attachment natively WITHOUT touching body HTML (zero risk to existing attachments)
                        try
                            make new attachment at end of attachments of targetNote with data imgFileRef
                            set statusMsg to "已追加截屏到「" & noteTitle & "」"
                        on error
                            set targetNote to make new note at targetFolder with properties {body:fallbackBody}
                            set statusMsg to "已另建截屏「" & fallbackTitle & "」（已保护原笔记）"
                        end try
                    end if
                end if
            end if
        end if

        if openAfter is "1" then
            set statusMsg to my openNoteSafely(targetNote, statusMsg)
        end if

        return statusMsg
    end tell
end run
"""


FRAGILE_HTML_TOKENS = (
    "<object",
    "<img",
    "<table",
    "<ul",
    "<ol",
    "<input",
    "<iframe",
    "<audio",
    "<video",
    "<svg",
    "<a ",
    "<a>",
    "<h1",
    "<h2",
    "<h3",
    "<h4",
    "<h5",
    "<h6",
    "<blockquote",
    "<pre",
    "<code",
    "<hr",
    "<style",
    "<script",
    "<form",
    "<canvas",
    "<embed",
    "<applet",
    "apple-checklist",
    "attachment",
)

TOTAL_SCREENSHOT_BUDGET_SEC = 13.5
WRITE_RESERVE_SEC = 3.5
SIPS_RESERVE_SEC = 1.5
MIN_WRITE_TIME_SEC = 1.2


def _truthy(val: str | None) -> bool:
    return (val or "").strip().lower() in {"1", "true", "yes"}


def _clean_text_preserving_indent(raw: str) -> str:
    """Strip leading/trailing blank lines while preserving leading indentation of code lines."""
    normalized = raw.replace("\r\n", "\n").replace("\r", "\n")
    lines = normalized.split("\n")
    while lines and not lines[0].strip():
        lines.pop(0)
    while lines and not lines[-1].strip():
        lines.pop()
    return "\n".join(lines)


def _text_to_html(text: str) -> str:
    """Convert text to simple HTML while preserving indentation and consecutive spaces."""
    html_lines: list[str] = []
    for line in text.split("\n"):
        expanded = line.replace("\t", "    ")
        esc = html.escape(expanded, quote=True)
        esc = re.sub(r"^ +", lambda m: "&nbsp;" * len(m.group(0)), esc)
        esc = re.sub(r" {2,}", lambda m: " " + "&nbsp;" * (len(m.group(0)) - 1), esc)
        html_lines.append(esc)
    return "<br>".join(html_lines)


def _is_http_url(url: str) -> bool:
    low = url.strip().lower()
    return low.startswith("http://") or low.startswith("https://")


def has_unsafe_rich_html(existing_html: str) -> bool:
    low = (existing_html or "").lower()
    return any(tok in low for tok in FRAGILE_HTML_TOKENS)


def has_screen_capture_access() -> bool:
    try:
        cg = ctypes.cdll.LoadLibrary(
            "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics"
        )
        cg.CGPreflightScreenCaptureAccess.restype = ctypes.c_bool
        return bool(cg.CGPreflightScreenCaptureAccess())
    except Exception:
        return False


def find_window_id_for_bundle_id(bundle_id: str, timeout: float = 1.0) -> str:
    if not bundle_id or timeout <= 0.2:
        return ""
    try:
        rc, out, _err = _run_managed(
            ["/usr/bin/osascript", "-l", "JavaScript", "-", bundle_id],
            input_data=WINDOW_ID_JXA,
            text=True,
            timeout=timeout,
        )
        if rc == 0:
            win_id = out.strip()
            if win_id.isdigit():
                return win_id
    except Exception:
        pass
    return ""


def _build_text_meta_html(
    timestamp: str,
    include_meta: bool,
    app_name: str,
    browser_url: str,
) -> str:
    """Render metadata using plain-text URLs (no <a> anchor tags) so Notes body stays safe to append."""
    if not include_meta:
        return ""
    parts: list[str] = [html.escape(timestamp, quote=True)]
    app_clean = (app_name or "").strip()
    if app_clean:
        parts.append(html.escape(app_clean, quote=True))
    url_clean = (browser_url or "").strip()
    if url_clean and _is_http_url(url_clean):
        parts.append(html.escape(url_clean, quote=True))
    return f'<div><span style="color:#888888;font-size:12px">{" · ".join(parts)}</span></div>'


def build_text_payload(
    text: str,
    mode: str = "append",
    note_title: str = "划词摘录",
    folder_name: str = "",
    include_meta: bool = True,
    open_after: bool = False,
    app_name: str = "",
    browser_url: str = "",
    now: dt.datetime | None = None,
) -> dict[str, str]:
    if not (text or "").strip():
        raise ValueError("没有可写入的选中文本")
    cleaned = _clean_text_preserving_indent(text)

    op_mode = (mode or "append").strip().lower()
    if op_mode not in {"append", "daily", "new"}:
        op_mode = "append"

    now_dt = now or dt.datetime.now()
    timestamp = now_dt.strftime("%Y-%m-%d %H:%M")
    base_title = (note_title or "").strip() or "划词摘录"

    if op_mode == "append":
        target_title = base_title
        fallback_title = f"{target_title} {timestamp}"
    elif op_mode == "daily":
        target_title = f"{now_dt.date().isoformat()} {base_title}"
        fallback_title = f"{target_title} {now_dt.strftime('%H:%M')}"
    else:
        first_line = next((ln.strip() for ln in cleaned.split("\n") if ln.strip()), "")
        first_line = re.sub(r"\s+", " ", first_line)
        target_title = first_line[:40] if first_line else f"摘录 {timestamp}"
        fallback_title = f"{target_title} {timestamp}"

    meta_html = _build_text_meta_html(timestamp, include_meta, app_name, browser_url)
    content_html = f"<div>{_text_to_html(cleaned)}</div>"
    title_html = f'<div><b><span style="font-size:18px">{html.escape(target_title, quote=True)}</span></b></div>'
    fallback_title_html = f'<div><b><span style="font-size:18px">{html.escape(fallback_title, quote=True)}</span></b></div>'

    return {
        "op_mode": op_mode,
        "folder_name": (folder_name or "").strip(),
        "target_title": target_title,
        "fallback_title": fallback_title,
        "append_html": f"<div><br></div>{meta_html}{content_html}",
        "create_body": f"{title_html}{meta_html}{content_html}",
        "fallback_body": f"{fallback_title_html}{meta_html}{content_html}",
        "open_after": "1" if open_after else "0",
        "timestamp": timestamp,
    }


def build_screenshot_payload(
    image_bytes: bytes,
    mode: str = "append",
    note_title: str = "划词截屏",
    folder_name: str = "",
    open_after: bool = False,
    now: dt.datetime | None = None,
) -> dict[str, str]:
    """Build pure-screenshot HTML without unrelated text, browser URLs, or app metadata."""
    if not image_bytes:
        raise ValueError("没有可写入的截屏图片")

    op_mode = (mode or "append").strip().lower()
    if op_mode not in {"append", "daily", "new"}:
        op_mode = "append"

    now_dt = now or dt.datetime.now()
    timestamp = now_dt.strftime("%Y-%m-%d %H:%M")
    base_title = (note_title or "").strip() or "划词截屏"

    if op_mode == "append":
        target_title = base_title
        fallback_title = f"{target_title} {timestamp}"
    elif op_mode == "daily":
        target_title = f"{now_dt.date().isoformat()} {base_title}"
        fallback_title = f"{target_title} {now_dt.strftime('%H:%M')}"
    else:
        target_title = f"{base_title} {timestamp}"
        fallback_title = target_title

    b64 = base64.b64encode(image_bytes).decode("ascii")
    image_html = (
        '<div style="margin-top:6px">'
        f'<img style="max-width:100%;height:auto;" src="data:image/jpeg;base64,{b64}">'
        "</div>"
    )
    title_html = f'<div><b><span style="font-size:18px">{html.escape(target_title, quote=True)}</span></b></div>'
    fallback_title_html = f'<div><b><span style="font-size:18px">{html.escape(fallback_title, quote=True)}</span></b></div>'

    return {
        "op_mode": op_mode,
        "folder_name": (folder_name or "").strip(),
        "target_title": target_title,
        "fallback_title": fallback_title,
        "create_body": f"{title_html}{image_html}",
        "fallback_body": f"{fallback_title_html}{image_html}",
        "open_after": "1" if open_after else "0",
        "timestamp": timestamp,
    }


def _create_private_temp_dir(prefix: str) -> str:
    tmp_dir = tempfile.mkdtemp(prefix=prefix)
    os.chmod(tmp_dir, 0o700)
    _TEMP_PATHS.append(tmp_dir)
    return tmp_dir


def _write_utf8(path: str, content: str) -> None:
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(content)


def _capture_screenshot_file(
    capture_mode: str,
    source_bundle_id: str,
    tmp_dir: str,
    deadline: float,
) -> tuple[str | None, bytes | None, str, int]:
    """Capture screenshot into distinct per-attempt files strictly inside total deadline."""
    win_raw_path = os.path.join(tmp_dir, "window_raw.jpg")
    inter_raw_path = os.path.join(tmp_dir, "interactive_raw.jpg")
    opt_path = os.path.join(tmp_dir, "screenshot.jpg")

    mode = (capture_mode or "interactive").strip().lower()
    if mode not in {"interactive", "window"}:
        mode = "interactive"

    def capture_remaining() -> float:
        return deadline - WRITE_RESERVE_SEC - SIPS_RESERVE_SEC - time.monotonic()

    captured_path: str | None = None
    window_err = ""

    if mode == "window" and has_screen_capture_access():
        rem = capture_remaining()
        if rem > 0.5:
            win_id = find_window_id_for_bundle_id(source_bundle_id, timeout=min(1.0, rem))
            rem = capture_remaining()
            if win_id and rem > 0.5:
                try:
                    rc, _o, err = _run_managed(
                        ["/usr/sbin/screencapture", "-x", "-o", "-l", win_id, "-t", "jpg", win_raw_path],
                        text=False,
                        timeout=min(2.0, rem),
                    )
                    if rc == 0 and os.path.exists(win_raw_path) and os.path.getsize(win_raw_path) > 0:
                        captured_path = win_raw_path
                    elif rc != 0:
                        window_err = err.strip()
                except subprocess.TimeoutExpired:
                    captured_path = None
                if captured_path is None and os.path.exists(win_raw_path):
                    try:
                        os.remove(win_raw_path)
                    except OSError:
                        pass

    if captured_path is None:
        rem = capture_remaining()
        if rem <= 0.5:
            return None, None, "截屏超时，请重试", 124
        try:
            rc, _o, err = _run_managed(
                ["/usr/sbin/screencapture", "-x", "-i", "-t", "jpg", inter_raw_path],
                text=False,
                timeout=min(8.5, rem),
            )
        except subprocess.TimeoutExpired:
            return None, None, "截屏超时，请重试", 124

        if rc != 0:
            detail = err.strip() or window_err or f"screencapture 退出码 {rc}"
            return None, None, f"截屏失败：{detail}", rc
        if not os.path.exists(inter_raw_path) or os.path.getsize(inter_raw_path) == 0:
            # On macOS, pressing Esc in `screencapture -i` exits 0 without writing the file.
            return None, None, "已取消截屏", 0
        captured_path = inter_raw_path

    final_path = captured_path
    sips_rem = min(SIPS_RESERVE_SEC, deadline - WRITE_RESERVE_SEC - time.monotonic())
    if sips_rem >= 0.4:
        try:
            rc, _o, _e = _run_managed(
                [
                    "/usr/bin/sips",
                    "-Z",
                    "1440",
                    "--setProperty",
                    "formatOptions",
                    "82",
                    captured_path,
                    "--out",
                    opt_path,
                ],
                text=False,
                timeout=sips_rem,
            )
            if rc == 0 and os.path.exists(opt_path) and os.path.getsize(opt_path) > 0:
                final_path = opt_path
        except Exception:
            final_path = captured_path

    if not os.path.exists(final_path) or os.path.getsize(final_path) == 0:
        return None, None, "截屏文件为空", 1

    with open(final_path, "rb") as fh:
        data = fh.read()
    return final_path, data, "ok", 0


def run_text() -> int:
    _install_signal_handlers()
    raw_text = os.environ.get("POPCLIP_TEXT") or sys.stdin.read()

    try:
        payload = build_text_payload(
            text=raw_text,
            mode=os.environ.get("POPCLIP_OPTION_MODE", "append"),
            note_title=os.environ.get("POPCLIP_OPTION_NOTETITLE", "划词摘录"),
            folder_name=os.environ.get("POPCLIP_OPTION_FOLDERNAME", ""),
            include_meta=_truthy(os.environ.get("POPCLIP_OPTION_INCLUDEMETA", "1")),
            open_after=_truthy(os.environ.get("POPCLIP_OPTION_OPENAFTER", "0")),
            app_name=os.environ.get("POPCLIP_APP_NAME", ""),
            browser_url=os.environ.get("POPCLIP_BROWSER_URL", ""),
        )
    except ValueError as exc:
        print(str(exc), file=sys.stderr)
        return 1

    try:
        tmp_dir = _create_private_temp_dir("hc_notes_txt_")
        _write_utf8(os.path.join(tmp_dir, "op_mode.txt"), payload["op_mode"])
        _write_utf8(os.path.join(tmp_dir, "folder_name.txt"), payload["folder_name"])
        _write_utf8(os.path.join(tmp_dir, "note_title.txt"), payload["target_title"])
        _write_utf8(os.path.join(tmp_dir, "fallback_title.txt"), payload["fallback_title"])
        _write_utf8(os.path.join(tmp_dir, "open_after.txt"), payload["open_after"])
        _write_utf8(os.path.join(tmp_dir, "append.html"), payload["append_html"])
        _write_utf8(os.path.join(tmp_dir, "create.html"), payload["create_body"])
        _write_utf8(os.path.join(tmp_dir, "fallback.html"), payload["fallback_body"])

        rc, out, err = _run_managed(
            ["/usr/bin/osascript", "-", tmp_dir],
            input_data=TEXT_APPLESCRIPT,
            text=True,
            timeout=10.0,
        )
        if rc != 0:
            print(err.strip() or f"写入备忘录失败（退出码 {rc}）", file=sys.stderr)
            return rc
        status = out.strip()
        if status:
            print(status)
        return 0
    except subprocess.TimeoutExpired:
        print("写入备忘录超时", file=sys.stderr)
        return 124
    finally:
        _cleanup_resources()


def run_screenshot() -> int:
    _install_signal_handlers()
    deadline = time.monotonic() + TOTAL_SCREENSHOT_BUDGET_SEC
    try:
        tmp_dir = _create_private_temp_dir("hc_notes_img_")
        capture_mode = os.environ.get("POPCLIP_OPTION_SCREENSHOTCAPTUREMODE", "interactive")
        source_bundle_id = os.environ.get("POPCLIP_BUNDLE_IDENTIFIER", "").strip()

        img_path, img_bytes, cap_msg, cap_rc = _capture_screenshot_file(
            capture_mode, source_bundle_id, tmp_dir, deadline
        )
        if cap_rc != 0:
            print(cap_msg, file=sys.stderr)
            return cap_rc
        if not img_path or not img_bytes:
            print(cap_msg)
            return 0

        payload = build_screenshot_payload(
            image_bytes=img_bytes,
            mode=os.environ.get("POPCLIP_OPTION_MODE", "append"),
            note_title=os.environ.get("POPCLIP_OPTION_SCREENSHOTNOTETITLE", "划词截屏"),
            folder_name=os.environ.get("POPCLIP_OPTION_FOLDERNAME", ""),
            open_after=_truthy(os.environ.get("POPCLIP_OPTION_OPENAFTER", "0")),
        )

        _write_utf8(os.path.join(tmp_dir, "op_mode.txt"), payload["op_mode"])
        _write_utf8(os.path.join(tmp_dir, "folder_name.txt"), payload["folder_name"])
        _write_utf8(os.path.join(tmp_dir, "note_title.txt"), payload["target_title"])
        _write_utf8(os.path.join(tmp_dir, "fallback_title.txt"), payload["fallback_title"])
        _write_utf8(os.path.join(tmp_dir, "open_after.txt"), payload["open_after"])
        _write_utf8(os.path.join(tmp_dir, "create.html"), payload["create_body"])
        _write_utf8(os.path.join(tmp_dir, "fallback.html"), payload["fallback_body"])
        _write_utf8(os.path.join(tmp_dir, "image_path.txt"), img_path)

        write_remaining = deadline - time.monotonic()
        if write_remaining < MIN_WRITE_TIME_SEC:
            print("截屏写入剩余时间不足，已超时取消", file=sys.stderr)
            return 124

        rc, out, err = _run_managed(
            ["/usr/bin/osascript", "-", tmp_dir],
            input_data=SCREENSHOT_APPLESCRIPT,
            text=True,
            timeout=write_remaining,
        )
        if rc != 0:
            print(err.strip() or f"写入截屏备忘录失败（退出码 {rc}）", file=sys.stderr)
            return rc
        status = out.strip()
        if status:
            print(status)
        return 0
    except subprocess.TimeoutExpired:
        print("写入截屏备忘录超时", file=sys.stderr)
        return 124
    finally:
        _cleanup_resources()


if __name__ == "__main__":
    action = sys.argv[1] if len(sys.argv) > 1 else "text"
    raise SystemExit(run_screenshot() if action == "screenshot" else run_text())
