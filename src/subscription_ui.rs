use super::*;
use windows_sys::Win32::UI::{
    Controls::{EM_SETLIMITTEXT, EM_SETSEL},
    Input::KeyboardAndMouse::{GetKeyState, SetFocus},
};
pub const NAME: i32 = 301;
pub const ADDRESS: i32 = 302;
const FIELDS: [(i32, i32, usize); 2] = [(NAME, 75, 48), (ADDRESS, 143, 8192)];
const FIELD_HEIGHT: i32 = 38;
const ACTION_Y: i32 = HEIGHT - 30;
const ACTION_TOP: i32 = ACTION_Y - 17;
const HIT_TOP: i32 = ACTION_Y - 19;
const HIT_BOTTOM: i32 = ACTION_Y + 19;
pub const VISIBLE: usize = ((HEIGHT - 84) / 56) as usize;
const ICON_ID: i32 = 100;
const ICON_TOP: i32 = 274;
// Persisted palette indices. Append new icons without reordering existing ones.
pub const ICONS: [(char, u32); 12] = [
    ('\u{E774}', 0x91baff), // Globe
    ('\u{E709}', 0x70e1c0), // Airplane
    ('\u{E734}', 0xffd166), // Star
    ('\u{E753}', 0xb59af7), // Moon
    ('\u{E806}', 0xff908b), // Heart
    ('\u{E701}', 0x6dd9f7), // Wi-Fi
    ('\u{E80F}', 0xffb270), // Home
    ('\u{E708}', 0x93dc91), // Map pin
    ('\u{E72E}', 0xc3adff), // Lock
    ('\u{E706}', 0xffda80), // Brightness
    ('\u{E8B7}', 0x81bfff), // Folder
    ('\u{E7C1}', 0xff9ecd), // Flag
];
impl Paint<'_> {
    pub unsafe fn source_icon(&self, index: usize, x: i32, y: i32, size: i32) {
        let (glyph, color) = ICONS[index % ICONS.len()];
        self.icon(glyph, x, y, size, color);
    }
}
pub fn parent(page: Page) -> Page {
    match page {
        Page::Subscriptions => Page::Settings,
        Page::Editor => Page::Subscriptions,
        _ => Page::Home,
    }
}
pub unsafe fn fields(w: HWND) {
    let (name, url, scale) = {
        let a = UI.get().unwrap().lock().unwrap();
        if a.page != Page::Editor {
            return;
        }
        let s = a.sub.list.get(a.sub.index);
        (
            s.map(|s| s.name.clone()).unwrap_or_default(),
            s.map(|s| s.url.clone()).unwrap_or_default(),
            a.scale,
        )
    };
    let px = |v: i32| (v as f32 * scale).round() as i32;
    let font = CreateFontW(
        -px(14),
        0,
        0,
        0,
        400,
        0,
        0,
        0,
        1,
        0,
        0,
        5,
        0,
        wide("Microsoft YaHei UI").as_ptr(),
    );
    for (id, top, limit) in FIELDS {
        let value = if id == NAME { &name } else { &url };
        let edit = CreateWindowExW(
            0,
            wide("EDIT").as_ptr(),
            wide(value).as_ptr(),
            WS_CHILD | WS_VISIBLE | WS_TABSTOP | ES_AUTOHSCROLL as u32,
            px(24),
            px(top + 8),
            px(311),
            px(23),
            w,
            id as _,
            GetModuleHandleW(null()),
            null(),
        );
        SendMessageW(edit, WM_SETFONT, font as _, 1);
        SendMessageW(edit, EM_SETLIMITTEXT, limit, 0);
    }
    SetFocus(GetDlgItem(w, NAME));
    SendDlgItemMessageW(w, NAME, EM_SETSEL, 0, -1);
}
pub unsafe fn focus_at(w: HWND, l: LPARAM) {
    if GetDlgItem(w, NAME).is_null() {
        return;
    }
    // Clicks inside the native edits go to them directly. Keep each field's
    // painted padding clickable and move focus to the panel everywhere else.
    let scale = GetDpiForWindow(w) as f32 / 96.;
    let x = l as i16 as f32 / scale;
    let y = (l >> 16) as i16 as f32 / scale;
    for (id, top, _) in FIELDS {
        if (12.0..348.0).contains(&x) && (top as f32..(top + FIELD_HEIGHT) as f32).contains(&y) {
            SetFocus(GetDlgItem(w, id));
            return;
        }
    }
    SetFocus(w);
}
pub unsafe fn remove_fields(w: HWND) {
    let name = GetDlgItem(w, NAME);
    if name.is_null() {
        return;
    }
    let font = SendMessageW(name, WM_GETFONT, 0, 0);
    SetFocus(w);
    DestroyWindow(name);
    DestroyWindow(GetDlgItem(w, ADDRESS));
    DeleteObject(font as _);
}
unsafe fn text(w: HWND, id: i32) -> String {
    let mut b = [0u16; 8194];
    let len = GetDlgItemTextW(w, id, b.as_mut_ptr(), b.len() as i32);
    String::from_utf16_lossy(&b[..len as usize])
        .trim()
        .to_owned()
}
pub unsafe fn key(w: HWND, m: &MSG) -> bool {
    if m.message == WM_KEYDOWN && m.hwnd == w && m.wParam == 9 && !GetDlgItem(w, NAME).is_null() {
        SetFocus(GetDlgItem(
            w,
            if GetKeyState(16) < 0 { ADDRESS } else { NAME },
        ));
        return true;
    }
    if m.message != WM_KEYDOWN || m.hwnd == w || GetParent(m.hwnd) != w {
        return false;
    }
    match m.wParam {
        9 => {
            SetFocus(GetDlgItem(
                w,
                if GetDlgCtrlID(m.hwnd) == NAME {
                    ADDRESS
                } else {
                    NAME
                },
            ));
        }
        13 => {
            action(w, 23);
        }
        27 => {
            action(w, 2);
        }
        65 if GetKeyState(17) < 0 => {
            SendMessageW(m.hwnd, EM_SETSEL, 0, -1);
        }
        _ => return false,
    }
    true
}
pub fn hit(a: &App, x: i32, y: i32) -> i32 {
    if !(12..348).contains(&x) {
        return -1;
    }
    match a.page {
        Page::Settings if (120..172).contains(&y) => 20,
        Page::Settings if (180..244).contains(&y) => 6,
        Page::Subscriptions => {
            if a.sub.list.is_empty() {
                return if (140..180).contains(&y) { 21 } else { -1 };
            }
            if y >= 48 && y < 48 + 56 * VISIBLE as i32 {
                let i = (y - 48) / 56;
                if a.sub.offset + (i as usize) < a.sub.list.len() {
                    return 30 + i * 2 + if x >= 293 { 1 } else { 0 };
                }
            }
            -1
        }
        Page::Editor => match y {
            183..=232 => 22,
            y if (ICON_TOP..ICON_TOP + 96).contains(&y) => {
                ICON_ID + (y - ICON_TOP) / 48 * 6 + (x - 12) / 56
            }
            HIT_TOP..=HIT_BOTTOM if x >= 238 => 23,
            HIT_TOP..=HIT_BOTTOM if x <= 143 && a.sub.index < a.sub.list.len() => 24,
            _ => -1,
        },
        _ => -1,
    }
}
fn elapsed(t: u64) -> String {
    let dt = now().saturating_sub(t);
    match dt {
        0..=59 => "刚刚更新".into(),
        60..=3599 => format!("{} 分钟前更新", dt / 60),
        3600..=86399 => format!("{} 小时前更新", dt / 3600),
        _ => format!("{} 天前更新", dt / 86400),
    }
}
fn active_source_index(a: &App) -> Option<usize> {
    if a.sub.list.is_empty() {
        return None;
    }
    if a.sub.list.len() == 1 {
        return Some(0);
    }
    let current = actual(&a.state);
    if !current.is_empty() {
        let mut cursor = 1usize;
        for (i, source) in a.sub.list.iter().enumerate() {
            let end = cursor + source.nodes.len();
            if a.catalog
                .all
                .get(cursor..end)
                .is_some_and(|slice| slice.iter().any(|name| name == current))
            {
                return Some(i);
            }
            cursor = end;
        }
    }
    a.catalog
        .scope
        .checked_sub(1)
        .filter(|&i| i < a.sub.list.len())
}
pub unsafe fn paint(a: &App, g: &Paint) {
    let sub = &a.sub;
    let h = a.hover;
    let note = if sub.failure { 0xff857b } else { GRAY };
    if a.page == Page::Subscriptions {
        g.label("订阅管理", (150, 24, 110), 15, true, INK, false);
        if sub.list.is_empty() {
            g.card(12, 48, 336, 84, false);
            g.label("暂无订阅", (148, 90, 80), 13, false, GRAY, false);
            g.card(12, 140, 336, 40, h == 21);
            g.icon('\u{E710}', 35, 160, 15, INK);
            g.label("添加订阅", (54, 160, 180), 14, false, INK, false);
        } else {
            if sub.list.len() > 1 {
                if h == 25 {
                    g.surface(242, 8, 32, 32, false)
                }
                g.icon(
                    '\u{E72C}',
                    258,
                    24,
                    16,
                    if sub.working {
                        MUTED
                    } else if h == 25 {
                        INK
                    } else {
                        GRAY
                    },
                );
            }
            if h == 21 {
                g.surface(278, 8, 32, 32, false)
            }
            g.icon('\u{E710}', 294, 24, 16, if h == 21 { INK } else { GRAY });
            let active = active_source_index(a);
            for (i, s) in sub.list.iter().skip(sub.offset).take(VISIBLE).enumerate() {
                let source_index = sub.offset + i;
                let y = 73 + i as i32 * 56;
                let id = 30 + i as i32 * 2;
                let failed = s.retry > now();
                g.card(12, y - 25, 336, 50, h == id);
                g.source_icon(s.icon.unwrap_or_default(), 35, y, 18);
                let name_x = if active == Some(source_index) {
                    g.rect(55, y - 13, 6, 6, 3, 0x4da3ff);
                    67
                } else {
                    55
                };
                g.label(
                    &s.name,
                    (name_x, y - 10, 290 - name_x),
                    14,
                    false,
                    INK,
                    false,
                );
                let meta = if failed {
                    format!("{} 个节点 · 更新失败", s.nodes.len())
                } else if s.hours == 0 {
                    format!("{} 个节点 · {}", s.nodes.len(), elapsed(s.updated))
                } else {
                    format!(
                        "{} 个节点 · {} · 每 {} 小时",
                        s.nodes.len(),
                        elapsed(s.updated),
                        s.hours
                    )
                };
                g.label(
                    &meta,
                    (55, y + 11, 235),
                    12,
                    false,
                    if failed { 0xff857b } else { GRAY },
                    false,
                );
                if h == id + 1 {
                    g.surface(299, y - 16, 34, 32, false)
                }
                g.icon(
                    '\u{E72C}',
                    316,
                    y,
                    16,
                    if sub.working { MUTED } else { INK },
                );
            }
            if sub.list.len() > VISIBLE {
                let track = 56 * VISIBLE as i32;
                let thumb = (track * VISIBLE as i32 / sub.list.len() as i32).max(16);
                let pos = (track - thumb) * sub.offset as i32 / (sub.list.len() - VISIBLE) as i32;
                g.rect(352, 48 + pos, 3, thumb, 2, 0x646464)
            }
        }
        if !sub.note.is_empty() {
            g.label(&sub.note, (20, HEIGHT - 20, 324), 12, false, note, false);
        }
    } else {
        let editing = sub.index < sub.list.len();
        g.label(
            if editing {
                "编辑订阅"
            } else {
                "添加订阅"
            },
            (150, 24, 110),
            15,
            true,
            INK,
            false,
        );
        for (id, top, _) in FIELDS {
            let label = if id == NAME {
                "订阅名称"
            } else {
                "订阅地址 · HTTPS"
            };
            g.label(label, (18, top - 16, 311), 13, false, GRAY, false);
            g.card(12, top, 336, FIELD_HEIGHT, false)
        }
        g.card(12, 185, 336, 46, h == 22);
        g.label("自动更新", (24, 208, 120), 14, false, INK, false);
        let mode = if sub.hours == 0 {
            "关闭".into()
        } else {
            format!("每 {} 小时", sub.hours)
        };
        g.label(&mode, (160, 208, 143), 13, false, GRAY, true);
        g.icon('\u{E895}', 322, 208, 14, GRAY);
        g.label("订阅图标", (18, 255, 160), 13, false, GRAY, false);
        for (i, &(_, color)) in ICONS.iter().enumerate() {
            let x = 40 + (i as i32 % 6) * 56;
            let y = ICON_TOP + 24 + (i as i32 / 6) * 48;
            if sub.icon == i {
                g.rect(x - 23, y - 21, 46, 42, 11, color);
                g.rect(x - 22, y - 20, 44, 40, 10, 0x303030);
            } else {
                g.card(x - 23, y - 21, 46, 42, h == ICON_ID + i as i32);
            }
            g.source_icon(i, x, y, 20);
        }
        if sub.confirm || !sub.note.is_empty() {
            let status = if sub.confirm {
                "再次点击确认删除，此操作无法撤销"
            } else {
                &sub.note
            };
            g.label(
                status,
                (18, 398, 326),
                12,
                false,
                if sub.confirm { 0xff857b } else { note },
                false,
            );
        }
        if editing {
            if sub.confirm {
                g.rect(12, ACTION_TOP, 112, 34, 8, 0x3b2224);
            } else if h == 24 {
                g.surface(12, ACTION_TOP, 104, 34, false)
            }
            g.label(
                if sub.confirm {
                    "再次点击删除"
                } else {
                    "删除订阅"
                },
                (22, ACTION_Y, 110),
                13,
                false,
                0xff857b,
                false,
            );
        }
        g.rect(
            240,
            ACTION_TOP,
            108,
            34,
            10,
            if h == 23 { 0xffffff } else { 0xe9e9e9 },
        );
        g.label(
            if sub.working {
                "处理中…"
            } else {
                "保存"
            },
            (if sub.working { 267 } else { 281 }, ACTION_Y, 78),
            13,
            true,
            0x181818,
            false,
        );
    }
}
pub unsafe fn action(w: HWND, id: i32) {
    let mut a = UI.get().unwrap().lock().unwrap();
    let page = a.page;
    let connected = a.tunnel || owned();
    let sub = &mut a.sub;
    if id == 2 {
        if sub.working && page == Page::Editor {
            return;
        }
        drop(a);
        navigate(w, parent(page));
        return;
    }
    if sub.working {
        return;
    }
    sub.failure = false;
    sub.note.clear();
    match id {
        20 => {
            drop(a);
            navigate(w, Page::Subscriptions);
            return;
        }
        21 | 30..=45 => {
            let i = if id == 21 {
                sub.list.len()
            } else {
                sub.offset + (id - 30) as usize / 2
            };
            if id != 21 && i >= sub.list.len() {
                return;
            }
            if id != 21 && id % 2 == 1 {
                sub.start(w, Change::Refresh(i));
            } else {
                sub.index = i;
                sub.confirm = false;
                sub.hours = sub.list.get(i).map_or(0, |s| s.hours);
                sub.icon = sub.list.get(i).and_then(|s| s.icon).unwrap_or(i) % ICONS.len();
                drop(a);
                navigate(w, Page::Editor);
                return;
            }
        }
        25 if sub.list.len() > 1 => {
            sub.start(w, Change::RefreshAll);
        }
        id if (ICON_ID..ICON_ID + ICONS.len() as i32).contains(&id) => {
            sub.confirm = false;
            sub.icon = (id - ICON_ID) as usize;
        }
        22 => {
            sub.confirm = false;
            sub.hours = match sub.hours {
                0 => 6,
                6 => 12,
                12 => 24,
                _ => 0,
            };
        }
        23 => {
            sub.confirm = false;
            sub.start(
                w,
                Change::Save(
                    sub.index,
                    text(w, NAME),
                    text(w, ADDRESS),
                    sub.hours,
                    sub.icon,
                ),
            );
        }
        24 if sub.index < sub.list.len() => {
            if sub.confirm {
                if sub.list.len() == 1 && connected {
                    sub.failure = true;
                    sub.note = "请先断开连接，再删除最后一条订阅".into();
                } else {
                    sub.start(w, Change::Delete(sub.index));
                }
                sub.confirm = false;
            } else {
                sub.confirm = true
            }
        }
        _ => {}
    }
    drop(a);
    InvalidateRect(w, null(), 0);
}
pub unsafe fn finish(w: HWND) {
    let mut a = UI.get().unwrap().lock().unwrap();
    let Some(result) = a.sub.result.take() else {
        return;
    };
    a.sub.working = false;
    let mut next = None;
    match result {
        Err(e) => {
            a.sub.note = e;
            a.sub.failure = true;
        }
        Ok((list, names)) => {
            let changed = a.sub.list.len() != list.len();
            let scope = a
                .catalog
                .scope
                .checked_sub(1)
                .and_then(|i| a.sub.list.get(i))
                .and_then(|prev| list.iter().position(|s| s.name == prev.name))
                .map_or(0, |i| i + 1);
            a.sub.list = list;
            a.sub.note = if changed {
                "订阅列表已更新"
            } else if a.page == Page::Editor {
                "已保存"
            } else {
                "更新成功"
            }
            .into();
            a.sub.offset = a.sub.offset.min(a.sub.list.len().saturating_sub(VISIBLE));
            a.catalog = tabs::Catalog::new(names, &a.sub.list, a.scale);
            a.select_source(scope);
            a.catalog.reveal(scope);
            a.start = 0;
            a.delay.clear();
            a.pressed = None;
            if a.page == Page::Editor || a.page == Page::Subscriptions {
                next = Some(Page::Subscriptions)
            } else if a.page == Page::Nodes {
                next = Some(if a.names.len() < 2 {
                    Page::Home
                } else {
                    Page::Nodes
                })
            }
            let _ = a.tx.send(String::new());
        }
    }
    drop(a);
    if let Some(page) = next {
        navigate(w, page)
    }
    InvalidateRect(w, null(), 0);
}
