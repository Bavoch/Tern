#[derive(Clone, Copy, Default)]
pub struct ConnectionLayout {
    pub name_width: i32,
    pub delay_x: i32,
    pub button_x: i32,
}

impl ConnectionLayout {
    pub const LEFT: i32 = 51;
    pub const TOP: i32 = 65;
    pub const HEIGHT: i32 = 28;
    pub const NAME_X: i32 = Self::LEFT + 8;

    pub fn new(name_width: i32, delay_width: i32) -> Self {
        let name_width = name_width.min(326 - Self::NAME_X - 34 - delay_width - 20);
        let delay_x = Self::NAME_X + name_width + 34;
        Self {
            name_width,
            delay_x,
            button_x: delay_x + delay_width + 20,
        }
    }

    pub fn right(self) -> i32 {
        self.delay_x - 10
    }

    pub fn hit(self, x: i32, y: i32) -> i32 {
        if self.button_x == 0 {
            return -1;
        }
        if (Self::LEFT..self.right()).contains(&x)
            && (Self::TOP..Self::TOP + Self::HEIGHT).contains(&y)
        {
            2
        } else if (self.delay_x - 5..self.button_x + 16).contains(&x) && (61..97).contains(&y) {
            3
        } else {
            -1
        }
    }
}

#[test]
fn only_name_and_chevron_select_nodes() {
    for width in [48, 500] {
        let row = ConnectionLayout::new(width, 78);
        assert_eq!(row.hit(37, 79), -1);
        assert_eq!(row.hit(60, 79), 2);
        assert_eq!(row.hit(row.right() - 12, 79), 2);
        assert_eq!(row.hit(row.right(), 79), -1);
        assert_eq!(row.hit(60, 60), -1);
        assert_eq!(row.hit(row.delay_x, 79), 3);
        assert_eq!(row.hit(row.button_x, 79), 3);
        assert_eq!(row.hit(345, 79), -1);
    }
}
