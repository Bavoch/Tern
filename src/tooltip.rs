use super::*;
use std::cell::Cell;
use windows_sys::Win32::UI::{Controls::*, Input::KeyboardAndMouse::GetDoubleClickTime};

pub const TIMER: usize = 5;

fn title(page: Page, hit: i32) -> Option<&'static str> {
    match (page, hit) {
        (_, 1) => Some("收起面板"),
        (Page::Home, 9) => Some("设置"),
        (Page::Home, 3) => Some("刷新节点延迟"),
        (Page::Nodes, 8) => Some("刷新节点延迟"),
        (Page::Settings, 26) => Some("让忽略系统代理的应用和游戏也能走代理"),
        (Page::Subscriptions, 21) => Some("添加订阅"),
        (Page::Subscriptions, 25) => Some("刷新全部订阅"),
        (Page::Subscriptions, n) if n >= 30 && n % 2 == 1 => Some("刷新订阅"),
        (Page::Subscriptions, n) if n >= 30 => Some("编辑订阅"),
        _ => None,
    }
}

thread_local! {
    static TIP: Cell<HWND> = const { Cell::new(null_mut()) };
}

fn tool(w: HWND) -> TTTOOLINFOW {
    TTTOOLINFOW {
        cbSize: size_of::<TTTOOLINFOW>() as u32,
        hwnd: w,
        uId: 1,
        uFlags: TTF_TRACK,
        ..Default::default()
    }
}

pub unsafe fn init(w: HWND) {
    InitCommonControls();
    let tip = CreateWindowExW(
        WS_EX_TOPMOST | WS_EX_NOACTIVATE,
        TOOLTIPS_CLASSW,
        null(),
        WS_POPUP | TTS_NOPREFIX | TTS_ALWAYSTIP,
        0,
        0,
        0,
        0,
        w,
        null_mut(),
        GetModuleHandleW(null()),
        null(),
    );
    if !tip.is_null() {
        SendMessageW(tip, TTM_SETMAXTIPWIDTH, 0, 260);
        SendMessageW(tip, TTM_ADDTOOLW, 0, &tool(w) as *const _ as _);
        TIP.set(tip);
    }
}

pub unsafe fn hide(w: HWND) {
    KillTimer(w, TIMER);
    let tip = TIP.get();
    if !tip.is_null() && IsWindowVisible(tip) != 0 {
        SendMessageW(tip, TTM_TRACKACTIVATE, 0, &tool(w) as *const _ as _);
    }
}

pub unsafe fn hover(w: HWND, page: Page, hit: i32) {
    let tip = TIP.get();
    if tip.is_null() {
        return;
    }
    let visible = IsWindowVisible(tip) != 0;
    hide(w);
    if title(page, hit).is_some() {
        if visible {
            show(w);
        } else {
            SetTimer(w, TIMER, GetDoubleClickTime(), None);
        }
    }
}

pub unsafe fn show(w: HWND) {
    KillTimer(w, TIMER);
    let tip = TIP.get();
    let mut pt = POINT::default();
    if tip.is_null()
        || IsWindowVisible(w) == 0
        || GetCursorPos(&mut pt) == 0
        || WindowFromPoint(pt) != w
    {
        return;
    }
    let mut local = pt;
    ScreenToClient(w, &mut local);
    let a = UI.get().unwrap().lock().unwrap();
    let hit = a.hit(
        (local.x as f32 / a.scale) as i32,
        (local.y as f32 / a.scale) as i32,
    );
    if hit != a.hover {
        return;
    }
    let Some(text) = title(a.page, hit) else {
        return;
    };
    pt.y += (18.0 * a.scale) as i32;
    drop(a);
    let mut label = wide(text);
    let info = TTTOOLINFOW {
        lpszText: label.as_mut_ptr(),
        ..tool(w)
    };
    let pos = (pt.x & 0xffff) | (pt.y << 16);
    SendMessageW(tip, TTM_UPDATETIPTEXTW, 0, &info as *const _ as _);
    SendMessageW(tip, TTM_TRACKPOSITION, 0, pos as _);
    SendMessageW(tip, TTM_TRACKACTIVATE, 1, &info as *const _ as _);
}

#[test]
fn settings_info_tooltip() {
    assert_eq!(
        title(Page::Settings, 26),
        Some("让忽略系统代理的应用和游戏也能走代理")
    );
    assert_eq!(title(Page::Home, 26), None);
}

#[test]
fn subscription_actions_are_distinct() {
    assert_eq!(title(Page::Subscriptions, 21), Some("添加订阅"));
    assert_eq!(title(Page::Subscriptions, 25), Some("刷新全部订阅"));
    assert_eq!(title(Page::Subscriptions, 30), Some("编辑订阅"));
    assert_eq!(title(Page::Subscriptions, 31), Some("刷新订阅"));
    assert_eq!(title(Page::Nodes, 31), None);
}
