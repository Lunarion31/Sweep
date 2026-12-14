//! Display-only interpolation. Disk scans and successful operations own the numbers.
use super::Storage;
use sweep_core::storage::{Category, Totals, CATEGORIES};

#[derive(Default)]
pub struct Motion {
    from: Totals,
    target: Totals,
    start: f64,
    duration: f64,
    reset_until: f64,
    pub transfer: Option<Totals>,
    pub bursts: Vec<Burst>,
    pub hover: [f32; CATEGORIES.len()],
    last_time: f64,
    pub time: f64,
    pub sweeping: bool,
}
pub struct Burst {
    pub kind: Category,
    pub start: f64,
    pub from: f32,
    pub to: f32,
}
impl Motion {
    fn sample(&self, now: f64) -> Totals {
        let u = ((now - self.start) / self.duration.max(0.0001)).clamp(0., 1.);
        if u >= 1. {
            return self.target;
        }
        let k = u * u * (3. - 2. * u);
        std::array::from_fn(|i| (self.from[i] as f64 * (1. - k) + self.target[i] as f64 * k).round() as u64)
    }
    fn begin(&mut self, now: f64, to: Totals, duration: f64) {
        self.from = self.sample(now);
        self.target = to;
        self.start = now;
        self.duration = duration;
    }
    pub fn rescan(&mut self, now: f64) {
        self.transfer = None;
        self.bursts.clear();
        self.begin(now, Totals::default(), 0.72);
        self.reset_until = now + 0.72;
        self.sweeping = true;
    }
    pub fn update(&mut self, now: f64, values: Totals, capacity: u64, scanning: bool) -> Totals {
        self.time = now;
        self.bursts.retain(|b| now - b.start < 2.75);
        if now >= self.reset_until && values != self.target {
            let removing = !scanning
                && !self.sweeping
                && self.transfer.is_none()
                && self.target.iter().zip(values).any(|(&a, b)| a > b);
            self.begin(
                now,
                values,
                if removing {
                    1.95
                } else if scanning {
                    0.38
                } else {
                    0.82
                },
            );
            if removing {
                self.emit(capacity);
            }
        }
        self.sweeping = scanning || (self.sweeping && now < self.start + self.duration);
        self.sample(now)
    }
    fn emit(&mut self, capacity: u64) {
        if capacity == 0 {
            return;
        }
        let (mut old, mut new) = (0., 0.);
        for kind in CATEGORIES {
            let i = kind as usize;
            old += self.from[i] as f64 / capacity as f64;
            new += self.target[i] as f64 / capacity as f64;
            if self.from[i] > self.target[i] {
                self.bursts.push(Burst {
                    kind,
                    start: self.start,
                    from: old.min(1.) as f32,
                    to: new.min(1.) as f32,
                });
            }
        }
    }
    pub fn focus(&mut self, hot: Option<Category>) -> [f32; CATEGORIES.len()] {
        let dt = (self.time - self.last_time).clamp(0., 0.05);
        self.last_time = self.time;
        for kind in CATEGORIES {
            let value = &mut self.hover[kind as usize];
            let target = if hot == Some(kind) { 1. } else { 0. };
            *value += (target - *value) * (1. - (-dt * 22.).exp()) as f32;
            if (*value - target).abs() < 0.005 {
                *value = target;
            }
        }
        self.hover
    }
    pub fn moving(&self) -> bool {
        self.sweeping
            || self.time < self.start + self.duration
            || !self.bursts.is_empty()
            || self.hover.iter().any(|&x| x > 0.)
    }
}
impl Storage {
    pub fn moved(&mut self, entries: &[sweep_core::history::Entry], now: f64) {
        if entries.is_empty() {
            return;
        }
        let (Some(home), Some(disk)) = (self.stack.first(), self.disk) else {
            return;
        };
        let mut totals = CATEGORIES.map(|k| home.groups[k as usize].bytes);
        let other = Category::Other as usize;
        totals[other] = disk.used().saturating_sub(totals[..other].iter().sum());
        let dest = if cfg!(windows) {
            other
        } else {
            Category::Trash as usize
        };
        for entry in entries {
            if let Some(i) = home
                .groups
                .iter()
                .position(|g| g.items.iter().any(|e| entry.path.starts_with(&e.path)))
            {
                let n = entry.size.min(totals[i]);
                totals[i] -= n;
                totals[dest] += n;
            }
        }
        self.motion.begin(now, totals, 1.95);
        self.motion.emit(disk.total);
        self.motion.transfer = Some(totals);
        self.motion.sweeping = false;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn reset_then_retarget_without_jumping() {
        let mut m = Motion::default();
        let mut values = Totals::default();
        values[0] = 100;
        m.update(0., values, 200, false);
        m.rescan(1.);
        assert_eq!(m.update(1., values, 200, true)[0], 100);
        assert_eq!(m.update(1.72, values, 200, true)[0], 0);
        assert_eq!(m.update(3., values, 200, false)[0], 100);
    }
    #[test]
    fn shrinking_band_emits_then_settles() {
        let mut m = Motion::default();
        let mut v = Totals::default();
        v[0] = 60;
        m.update(0., v, 100, false);
        v[0] = 30;
        m.update(1., v, 100, false);
        assert_eq!(m.bursts.len(), 1);
        assert_eq!(m.update(4., v, 100, false), v);
        assert!(!m.moving());
    }
}
