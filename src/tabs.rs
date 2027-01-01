use super::*;
pub struct Catalog {
    pub all: Vec<String>,
    pub icons: std::collections::HashMap<String, usize>,
    pub scope: usize,
    offset: usize,
    tabs: Vec<(String, i32)>,
    pub overflow: bool,
}
const PAD: i32 = 11;
const ICON_SPACE: i32 = 20;
const GAP: i32 = 3;
const LEFT: i32 = 10;
const END: i32 = 350;
impl Catalog {
    pub unsafe fn new(all: Vec<String>, list: &[Source], scale: f32) -> Self {
        // Measure once when subscriptions change. Reuse the same widths for hits and drawing.
        let dc = CreateCompatibleDC(null_mut());
        let g = Paint(dc, scale, None);
        let mut tabs = vec![("全部".to_owned(), 49)];
        // Match the unique controller names before the visible list is sorted.
        let icons = all
            .iter()
            .skip(1)
            .cloned()
            .zip(
                list.iter()
                    .flat_map(|s| std::iter::repeat_n(s.icon.unwrap_or_default(), s.nodes.len())),
            )
            .collect();
        for (i, s) in list.iter().enumerate() {
            let name = if s.name.contains("://") || s.name.contains("token=") {
                format!("订阅 {}", i + 1)
            } else {
                s.name.clone()
            };
            let text = wide(&name);
            let mut width = 0;
            for bold in [false, true] {
                let font = g.text_font(&name, 13, bold);
                let old = SelectObject(dc, font);
                let mut size = SIZE::default();
                GetTextExtentPoint32W(dc, text.as_ptr(), (text.len() - 1) as i32, &mut size);
                width = width.max(size.cx);
                SelectObject(dc, old);
                DeleteObject(font);
            }
            tabs.push((
                name,
                ((width as f32 / scale).ceil() as i32 + PAD * 2 + ICON_SPACE).min(208),
            ));
        }
        DeleteDC(dc);
        let overflow = LEFT + tabs.iter().map(|t| t.1 + GAP).sum::<i32>() - GAP > END;
        Self {
            all,
            icons,
            scope: 0,
            offset: 0,
            tabs,
            overflow,
        }
    }
    fn visible(&self) -> impl Iterator<Item = (usize, i32, i32)> + '_ {
        let mut x = LEFT;
        let end = if self.overflow { 324 } else { END };
        std::iter::once(0)
            .chain(self.offset + 1..self.tabs.len())
            .map(move |i| {
                let width = self.tabs[i].1;
                let left = x;
                x += width + GAP;
                if i == 0 && self.overflow {
                    x += 20;
                }
                (i, left, width)
            })
            .take_while(move |(_, x, w)| x + w <= end)
    }
    fn more(&self) -> bool {
        self.visible()
            .last()
            .is_some_and(|(i, _, _)| i + 1 < self.tabs.len())
    }
    pub fn reveal(&mut self, scope: usize) {
        while self.overflow && self.offset < scope && !self.visible().any(|(i, _, _)| i == scope) {
            self.offset += 1
        }
    }
}
const TAB: i32 = 1000;
impl App {
    pub fn select_source(&mut self, scope: usize) {
        if scope > self.sub.list.len() {
            return;
        }
        self.catalog.scope = scope;
        self.names = if scope == 0 {
            self.catalog.all.clone()
        } else {
            let source = &self.sub.list[scope - 1];
            let start = 1 + self.sub.list[..scope - 1]
                .iter()
                .map(|s| s.nodes.len())
                .sum::<usize>();
            let mut out = vec![group(&source.name)];
            out.extend_from_slice(&self.catalog.all[start..start + source.nodes.len()]);
            out
        };
        rank_nodes(&mut self.names, &self.state);
        self.start = 0;
        self.wheel = 0;
        self.pressed = None;
        self.hover = -1;
    }
    pub fn tab_hit(&self, x: i32) -> i32 {
        if self.catalog.overflow {
            if (60..81).contains(&x) {
                return 6;
            }
            if (325..350).contains(&x) {
                return 7;
            }
        }
        self.catalog
            .visible()
            .find(|(_, l, w)| x >= *l && x < l + w)
            .map_or(-1, |(i, _, _)| TAB + i as i32)
    }
    pub unsafe fn paint_tabs(&self, g: &Paint) {
        let cat = &self.catalog;
        for (i, x, width) in cat.visible() {
            let active = cat.scope == i;
            let hover = self.hover == TAB + i as i32;
            if active || hover {
                g.surface(x, 49, width, 30, active)
            }
            let inset = if i == 0 { 0 } else { ICON_SPACE };
            if i > 0 {
                g.source_icon(
                    self.sub.list[i - 1].icon.unwrap_or_default(),
                    x + PAD + 7,
                    64,
                    14,
                );
            }
            g.label(
                &cat.tabs[i].0,
                (x + PAD + inset, 64, width - 2 * PAD + 2 - inset),
                13,
                active,
                if active || hover { INK } else { GRAY },
                false,
            )
        }
        if cat.overflow {
            g.mark(70, 64, -1, if cat.offset == 0 { 0x525252 } else { INK });
            g.mark(337, 64, 1, if cat.more() { INK } else { 0x525252 });
        }
    }
    pub fn shift_tabs(&mut self, by: isize) {
        if by < 0 || self.catalog.more() {
            self.catalog.offset = self.catalog.offset.saturating_add_signed(by);
        }
    }
}
