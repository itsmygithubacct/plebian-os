import select
import sys
import time
from pathlib import Path

sys.path.insert(0, "/usr/share/kilix-95")
from Xlib import X
from main import Desk  # main puts the Kilix SDK on sys.path, as at runtime
from apps.xpane import XPane
from widgets import Ev

output = Path(sys.argv[1])
desk = Desk(size=(1024, 768))
desk.shell.open_app("amp")
panes = [win for win in desk.wm.windows if isinstance(win, XPane)]
assert len(panes) == 1, [win.title for win in desk.wm.windows]
pane = panes[0]


def wait_for(predicate, label):
    end = time.monotonic() + 15
    while time.monotonic() < end:
        fds, _, _ = select.select(list(desk.fd_hooks), [], [], .1)
        for fd in fds:
            callback = desk.fd_hooks.get(fd)
            if callback:
                callback()
        for tick in list(desk.tick_hooks):
            tick(time.time())
        result = predicate()
        if result:
            return result
    raise AssertionError(label)


def viewable():
    windows = []
    for win in pane.xd.screen().root.query_tree().children:
        if win.get_attributes().map_state == X.IsViewable:
            geom = win.get_geometry()
            windows.append((win.id, win.get_wm_name(), geom.x, geom.y, geom.width, geom.height))
    return windows


def geometry(height, xid=None):
    if pane.frame_img is None:
        return None
    windows = viewable()
    candidates = [item for item in windows if item[1] == "kilix-amp"]
    if len(candidates) != 1:
        return None
    item = candidates[0]
    if item[4:] != (275, height) or (xid is not None and item[0] != xid):
        return None
    _, _, x, y, width, _ = item
    mask = pane.compose_mask
    if (mask.getpixel((x + width // 2, y + 50)) != 255 or
            mask.getpixel((x + width // 2, y + 150)) != (255 if height > 116 else 0)):
        return None
    return item, windows


def click(x, y, button=1):
    for down in (True, False):
        desk.dispatch_mouse(Ev(kind="mouse", btn=button, x=x, y=y, press=down))


def picture(name):
    desk.dirty = True
    desk.render()
    desk.fb.save(output / (name + ".png"))


try:
    assert not pane.fill, "Amp was started with generic fullscreen fill"
    (xid, _, x, y, width, _), windows = wait_for(
        lambda: geometry(348), "initial player and attached playlist dimensions")
    assert len(windows) == 1, windows
    print("AMP_DOCKED_275x348", flush=True)
    picture("playlist-open")
    click(pane.x + x + width - 8, pane.y + y + 116 + 9)
    wait_for(lambda: geometry(116, xid), "playlist close left the player visible")
    assert pane in desk.wm.windows and pane.app.poll() is None
    print("AMP_PLAYLIST_CLOSE_KEPT_PLAYER", flush=True)
    picture("playlist-closed")

    # The player's playlist toggle reopens the panel in the same X window.
    (_, _, x, y, _, _), _ = geometry(116, xid)
    click(pane.x + x + 252, pane.y + y + 64)
    wait_for(lambda: geometry(348, xid), "player playlist toggle did not reopen")
    print("AMP_PLAYLIST_REOPENED", flush=True)

    _, left, right = next(button for button in desk.taskbar._buttons() if button[0] is pane)
    click((left + right) // 2, desk.taskbar.rect()[1] + 5, button=3)
    menu = desk.menus.stack[-1]
    x0, y0, x1, y1 = next(rect for item, rect in menu.item_rects() if item.label == "Close")
    click((x0 + x1) // 2, (y0 + y1) // 2)
    assert pane not in desk.wm.windows and pane._dead and pane.app.poll() is not None
    print("AMP_TASKBAR_CLOSED_PANE", flush=True)
finally:
    if pane in desk.wm.windows:
        pane.close()
