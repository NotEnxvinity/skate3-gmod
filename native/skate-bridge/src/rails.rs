// Ported from chasmlol/2010-rust-rewrite-mashup (Apache-2.0) at f608f85,
// crates/render_anim/src/skate/rails.rs. Only the math crate changed.

//! Grind rails found in the map's collision: the lips a skater can grind.
//!
//! MW2 collision comes from brushes, the clip mesh and static model collision,
//! so the top of a ledge and its wall rarely share an edge vertex for vertex.
//! A lip is therefore found by probing the geometry around each edge of a
//! walkable face rather than by matching triangles: the ground must fall away
//! just past the edge and nothing may rise there. Surviving edges are merged
//! along their lines across seams and T-junctions, then chained into
//! polylines where they meet at a gentle turn, as the authoring tool does for
//! edges marked sharp.

use std::collections::{HashMap, hash_map::Entry};

use glam::Vec3;

/// A face this upward is walkable; its edges are rail candidates.
const UPWARD_Z: f32 = 0.65;
/// XY grid cell for probing, in map units (inches).
const CELL: f32 = 64.0;
/// How far past the lip the probes look.
const PROBE_OUT: f32 = 2.0;
/// Open space the ground must drop below the lip, just past it.
const MIN_DROP: f32 = 3.0;
/// Height above the lip the wall probe runs at.
const WALL_PROBE_UP: f32 = 3.0;
/// Clear height needed over a lip. The lower bars of a railing have the top
/// bar just above them: no board fits there, and a jump onto the railing
/// could be steered at them instead of at the top.
const HEADROOM: f32 = 24.0;
/// Two walkable faces this close to parallel are one surface, and the edge
/// they share is a seam in it.
const SAME_SURFACE: f32 = 0.99;
/// Widest bar that is one rail down its middle, as Skate 3 authors handrails,
/// not a ledge on either side. Its trucks reach 0.095 m (3.74 units) to each
/// side, so on anything narrower they find both edges at once, one truck each.
const MAX_BAR: f32 = 7.05;
/// The engine looks this far to each side of a rail, and this far above and
/// below, for the surface around it (0.09 m and 0.04 m). Surface on both
/// sides, or anything standing there, and it never grinds that rail.
const SIDE_PROBE: f32 = 0.09 / 0.0254;
const SIDE_REACH: f32 = 0.04 / 0.0254;
/// How far a rail drawn by hand may be from the edge it was meant for.
const SNAP: f32 = 32.0;
/// Shortest rail kept, after merging and chaining.
const MIN_RAIL: f32 = 24.0;
/// Steepest rail, as rise over length: stair handrails and ramp edges pass.
const MAX_SLOPE: f32 = 0.7;
/// Chains continue through a joint turning less than about 35 degrees.
const MIN_TURN_COS: f32 = 0.82;
/// The skate engine counts rails in a u16.
const MAX_RAILS: usize = u16::MAX as usize;

pub struct RailCensus {
    pub candidates: usize,
    pub lips: usize,
    pub runs: usize,
    pub rails: usize,
}

/// Rails over `tris` (map units, z up), each a polyline of two or more points.
pub fn find(tris: &[[Vec3; 3]]) -> (Vec<Vec<Vec3>>, RailCensus) {
    find_among(tris, tris.len())
}

/// Rails on the edges of the first `candidates` triangles only; the rest are
/// probed for the ground and walls around them but grow no rails of their own.
pub fn find_among(tris: &[[Vec3; 3]], candidates: usize) -> (Vec<Vec<Vec3>>, RailCensus) {
    let grid = Grid::build(tris);
    let mut probe = Probe {
        tris,
        grid: &grid,
        stamp: vec![0; tris.len()],
        round: 0,
        scratch: Vec::new(),
    };

    // Every edge of a walkable face, once. An edge shared by two faces of one
    // flat surface is a seam, not a lip: on a bar narrower than the probe is
    // long, the diagonal of its top passes for one and makes a crooked rail.
    let key = |v: Vec3| v.to_array().map(|x| (x * 8.).round() as i32);
    let mut edges: HashMap<([i32; 3], [i32; 3]), (Vec3, Vec3, Vec3, Vec3)> = HashMap::new();
    let mut seams = std::collections::HashSet::new();
    for tri in &tris[..candidates.min(tris.len())] {
        let normal = (tri[1] - tri[0]).cross(tri[2] - tri[0]).normalize_or_zero();
        if normal.z <= UPWARD_Z {
            continue;
        }
        let centroid = (tri[0] + tri[1] + tri[2]) / 3.;
        for i in 0..3 {
            let (a, b) = (tri[i], tri[(i + 1) % 3]);
            let (ka, kb) = (key(a), key(b));
            let k = if ka < kb { (ka, kb) } else { (kb, ka) };
            match edges.entry(k) {
                Entry::Vacant(slot) => {
                    slot.insert((a, b, normal, centroid));
                }
                Entry::Occupied(slot) => {
                    let (first, _, n, _) = *slot.get();
                    if key(first) == kb && n.dot(normal) >= SAME_SURFACE {
                        seams.insert(k);
                    }
                }
            }
        }
    }
    let candidates = edges.len();

    let mut lips = Vec::new();
    for (k, (a, b, normal, centroid)) in edges {
        if seams.contains(&k) {
            continue;
        }
        let along = b - a;
        let len = along.length();
        if len < 1. || along.z.abs() > MAX_SLOPE * len {
            continue;
        }
        let mid = (a + b) * 0.5;
        let mut out = along.cross(normal).normalize_or_zero();
        if out.dot(centroid - mid) > 0. {
            out = -out;
        }
        let samples: &[f32] = if len < 12. {
            &[0.5]
        } else {
            &[0.25, 0.5, 0.75]
        };
        let passing = samples
            .iter()
            .filter(|&&s| probe.is_lip(a + along * s, out))
            .count();
        if passing * 3 >= samples.len() * 2 {
            for (t0, t1) in probe.headroom(a, b, out) {
                let (a, b) = (a + along * t0, a + along * t1);
                lips.push(Lip { a, b, out });
            }
        }
    }
    let lip_count = lips.len();

    let runs = centre_bars(merge_collinear(lips), &mut probe);
    let run_count = runs.len();
    let mut rails = chain(runs);
    rails.retain(|rail| polyline_len(rail) >= MIN_RAIL);
    if rails.len() > MAX_RAILS {
        rails.sort_by(|a, b| polyline_len(b).total_cmp(&polyline_len(a)));
        rails.truncate(MAX_RAILS);
    }
    let census = RailCensus {
        candidates,
        lips: lip_count,
        runs: run_count,
        rails: rails.len(),
    };
    (rails, census)
}

/// An edge with open space past it, on the side `out` points to.
#[derive(Clone, Copy)]
struct Lip {
    a: Vec3,
    b: Vec3,
    out: Vec3,
}

/// HashMap order must not decide which way the chains run.
fn in_order(lips: &mut [Lip]) {
    let key = |r: &Lip| [r.a.x, r.a.y, r.a.z, r.b.x, r.b.y, r.b.z, r.out.x, r.out.y];
    lips.sort_by(|p, q| {
        key(p)
            .iter()
            .zip(key(q))
            .map(|(x, y)| x.total_cmp(&y))
            .find(|o| o.is_ne())
            .unwrap_or(std::cmp::Ordering::Equal)
    });
}

/// Bars too narrow to be two ledges get one rail along the middle of their
/// top, in place of the lips on either side. Everything else stays as it is.
fn centre_bars(runs: Vec<Lip>, probe: &mut Probe) -> Vec<(Vec3, Vec3)> {
    let mut near: HashMap<(i32, i32), Vec<usize>> = HashMap::new();
    let cells = |run: &Lip| {
        let steps = (run.a.distance(run.b) / (CELL * 0.5)).ceil().max(1.) as usize;
        let mut out: Vec<(i32, i32)> = Vec::new();
        for s in 0..=steps {
            let p = run.a.lerp(run.b, s as f32 / steps as f32);
            for x in cell_of(p.x - 8.)..=cell_of(p.x + 8.) {
                for y in cell_of(p.y - 8.)..=cell_of(p.y + 8.) {
                    if !out.contains(&(x, y)) {
                        out.push((x, y));
                    }
                }
            }
        }
        out
    };
    for (i, run) in runs.iter().enumerate() {
        for c in cells(run) {
            near.entry(c).or_default().push(i);
        }
    }
    // Lips facing away from each other across a narrow strip.
    let mut pairs = Vec::new();
    for (i, p) in runs.iter().enumerate() {
        let mut seen = std::collections::HashSet::new();
        let len = p.a.distance(p.b);
        let d = (p.b - p.a) / len;
        for c in cells(p) {
            for &j in &near[&c] {
                let q = &runs[j];
                if j <= i || !seen.insert(j) || !parallel(d, q) || p.out.dot(q.out) > -0.5 {
                    continue;
                }
                let (t0, t1) = span(p.a, d, len, q);
                if t1 - t0 < 4. {
                    continue;
                }
                let gap = across(p.a, d, q);
                let width = gap.truncate().length();
                if gap.dot(p.out) < 0. && (0.5..=MAX_BAR).contains(&width) && gap.z.abs() <= 1. {
                    pairs.push((width, i, j));
                }
            }
        }
    }
    // Widest first: a rounded bar has several creases inside its outer two.
    pairs.sort_by(|x, y| y.0.total_cmp(&x.0).then(x.1.cmp(&y.1)).then(x.2.cmp(&y.2)));
    let mut middles: Vec<(Lip, f32)> = Vec::new();
    let mut near_middle: HashMap<(i32, i32), Vec<usize>> = HashMap::new();
    let mut taken: Vec<Vec<(f32, f32)>> = vec![Vec::new(); runs.len()];
    for (width, i, j) in pairs {
        let p = runs[i];
        let len = p.a.distance(p.b);
        let d = (p.b - p.a) / len;
        let gap = across(p.a, d, &runs[j]);
        for (t0, t1) in left(span(p.a, d, len, &runs[j]), &taken[i]) {
            if t1 - t0 < 4. {
                continue;
            }
            let (a, b) = (p.a + d * t0 + gap * 0.5, p.a + d * t1 + gap * 0.5);
            let Some(lift) = probe.bar(a, b, gap.with_z(0.).normalize_or_zero()) else {
                continue;
            };
            taken[i].push((t0, t1));
            let middle = Lip {
                a: a + Vec3::Z * lift,
                b: b + Vec3::Z * lift,
                out: p.out,
            };
            for c in cells(&middle) {
                near_middle.entry(c).or_default().push(middles.len());
            }
            middles.push((middle, width * 0.5 + 0.3));
        }
    }
    // What is left of the lips beside no bar.
    let mut out = Vec::new();
    for run in &runs {
        let len = run.a.distance(run.b);
        let d = (run.b - run.a) / len;
        let mut covered = Vec::new();
        for c in cells(run) {
            for &m in near_middle.get(&c).into_iter().flatten() {
                let (middle, half) = &middles[m];
                let off = across(run.a, d, middle);
                if parallel(d, middle) && off.truncate().length() <= *half && off.z.abs() <= 3. {
                    covered.push(span(run.a, d, len, middle));
                }
            }
        }
        if covered.is_empty() {
            out.push(*run);
            continue;
        }
        for (t0, t1) in left((0., len), &covered) {
            if t1 - t0 >= MIN_RAIL {
                out.push(Lip {
                    a: run.a + d * t0,
                    b: run.a + d * t1,
                    out: run.out,
                });
            }
        }
    }
    // One side for all, so pieces of one bar found from either side join up.
    let middles = middles.into_iter().map(|(m, _)| Lip {
        out: Vec3::ZERO,
        ..m
    });
    out.extend(merge_collinear(middles.collect()));
    in_order(&mut out);
    out.into_iter().map(|l| (l.a, l.b)).collect()
}

fn parallel(d: Vec3, q: &Lip) -> bool {
    d.dot((q.b - q.a).normalize_or_zero()).abs() >= 0.998
}

/// The stretch of the line from `a` along `d` that `q` runs beside.
fn span(a: Vec3, d: Vec3, len: f32, q: &Lip) -> (f32, f32) {
    let (u, v) = ((q.a - a).dot(d), (q.b - a).dot(d));
    (u.min(v).max(0.), u.max(v).min(len))
}

/// From the line through `a` along `d` across to `q`'s middle.
fn across(a: Vec3, d: Vec3, q: &Lip) -> Vec3 {
    let to = (q.a + q.b) * 0.5 - a;
    to - d * to.dot(d)
}

/// `whole` with the spans in `taken` cut out.
fn left(whole: (f32, f32), taken: &[(f32, f32)]) -> Vec<(f32, f32)> {
    let mut taken = taken.to_vec();
    taken.sort_by(|x, y| x.0.total_cmp(&y.0));
    let mut out = Vec::new();
    let mut at = whole.0;
    for (t0, t1) in taken {
        if t1 <= t0 {
            continue;
        }
        if t0.min(whole.1) > at {
            out.push((at, t0.min(whole.1)));
        }
        at = at.max(t1);
    }
    if whole.1 > at {
        out.push((at, whole.1));
    }
    out
}

/// What became of a rail drawn by hand.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Snapped {
    /// Drawn away from any surface: kept as it is.
    Air,
    /// Down the middle of a narrow bar.
    Bar,
    /// On the nearest edge of something wider.
    Edge,
    /// On a surface with no edge close enough. The engine won't grind it.
    TooFar,
}

/// A rail drawn by hand, moved to where the engine will grind it: along the
/// middle of a narrow bar, or on the nearest edge of anything wider.
pub fn snap(tris: &[[Vec3; 3]], line: &[Vec3]) -> (Vec<Vec3>, Snapped) {
    let (mut lo, mut hi) = (Vec3::INFINITY, Vec3::NEG_INFINITY);
    for p in line {
        (lo, hi) = (lo.min(*p), hi.max(*p));
    }
    let (lo, hi) = (lo - (SNAP + 16.), hi + (SNAP + 16.));
    let close: Vec<[Vec3; 3]> = tris
        .iter()
        .filter(|t| {
            t[0].max(t[1]).max(t[2]).cmpge(lo).all() && t[0].min(t[1]).min(t[2]).cmple(hi).all()
        })
        .copied()
        .collect();
    let grid = Grid::build(&close);
    let mut probe = Probe {
        tris: &close,
        grid: &grid,
        stamp: vec![0; close.len()],
        round: 0,
        scratch: Vec::new(),
    };
    // Sideways at each point: across the way the line runs there.
    let sides: Vec<Vec3> = (0..line.len())
        .map(|i| {
            let along = line[(i + 1).min(line.len() - 1)] - line[i.saturating_sub(1)];
            along.cross(Vec3::Z).normalize_or_zero()
        })
        .collect();
    // How far the surface goes on to either side of each point.
    let mut reach: Vec<[Option<(f32, f32)>; 2]> = Vec::new();
    let mut top = Vec::new();
    for (p, side) in line.iter().zip(&sides) {
        let Some(p) = probe.onto(*p, *side) else {
            return (line.to_vec(), Snapped::Air);
        };
        reach.push([-1., 1.].map(|sign| probe.edge(p, *side * sign)));
        top.push(p);
    }
    let line = top;
    let all = |k: usize| reach.iter().map(|r| r[k]).collect::<Option<Vec<_>>>();
    let (left, right) = (all(0), all(1));
    if let (Some(l), Some(r)) = (&left, &right)
        && l.iter().zip(r).all(|(l, r)| l.0 + r.0 <= MAX_BAR)
    {
        let middle = (0..line.len()).map(|i| {
            let p = line[i] + sides[i] * ((r[i].0 - l[i].0) * 0.5);
            let z = probe.ground(p + Vec3::Z * 3., 6.);
            p.with_z(z.unwrap_or(p.z))
        });
        return (middle.collect(), Snapped::Bar);
    }
    let far = |edge: &Option<Vec<(f32, f32)>>| {
        edge.as_ref()
            .map_or(f32::INFINITY, |e| e.iter().map(|x| x.0).sum())
    };
    let (sign, edge) = if far(&left) <= far(&right) {
        (-1., left)
    } else {
        (1., right)
    };
    let Some(edge) = edge else {
        return (line, Snapped::TooFar);
    };
    let edge = (0..line.len())
        .map(|i| (line[i] + sides[i] * (sign * edge[i].0)).with_z(edge[i].1))
        .collect();
    (edge, Snapped::Edge)
}

fn polyline_len(points: &[Vec3]) -> f32 {
    points.windows(2).map(|w| w[0].distance(w[1])).sum()
}

struct Grid {
    cells: HashMap<(i32, i32), Vec<u32>>,
}

fn cell_of(v: f32) -> i32 {
    (v / CELL).floor() as i32
}

impl Grid {
    fn build(tris: &[[Vec3; 3]]) -> Self {
        let mut cells: HashMap<(i32, i32), Vec<u32>> = HashMap::new();
        for (index, tri) in tris.iter().enumerate() {
            let min = tri[0].min(tri[1]).min(tri[2]);
            let max = tri[0].max(tri[1]).max(tri[2]);
            for x in cell_of(min.x)..=cell_of(max.x) {
                for y in cell_of(min.y)..=cell_of(max.y) {
                    cells.entry((x, y)).or_default().push(index as u32);
                }
            }
        }
        Self { cells }
    }
}

struct Probe<'a> {
    tris: &'a [[Vec3; 3]],
    grid: &'a Grid,
    stamp: Vec<u32>,
    round: u32,
    scratch: Vec<u32>,
}

impl Probe<'_> {
    /// Past `p` along `out` the ground falls away and nothing rises.
    fn is_lip(&mut self, p: Vec3, out: Vec3) -> bool {
        let down_from = p + out * PROBE_OUT + Vec3::Z;
        if self.hit(down_from, -Vec3::Z, 1. + MIN_DROP) {
            return false;
        }
        let across_from = p - out + Vec3::Z * WALL_PROBE_UP;
        !self.hit(across_from, out, 2. + PROBE_OUT)
    }

    /// The stretches of the lip `a`..`b`, as fractions, with room for a board
    /// over them. A long ledge with a bench or a railing on part of it keeps
    /// the rest, and a lone post standing on it takes nothing away.
    fn headroom(&mut self, a: Vec3, b: Vec3, out: Vec3) -> Vec<(f32, f32)> {
        const STEP: f32 = 32.0;
        let n = (a.distance(b) / STEP).ceil().max(3.) as usize;
        let at = |i: usize| i as f32 / n as f32;
        let covered: Vec<bool> = (0..n)
            .map(|i| {
                let p = a.lerp(b, at(i) + 0.5 / n as f32);
                self.hit(p - out * 0.5 + Vec3::Z * 1.5, Vec3::Z, HEADROOM)
            })
            .collect();
        let mut spans = Vec::new();
        let mut open = Some(0);
        for i in 0..n {
            let beside = (i > 0 && covered[i - 1]) || (i + 1 < n && covered[i + 1]);
            if covered[i] && beside {
                if let Some(from) = open.take()
                    && from < i
                {
                    spans.push((at(from), at(i)));
                }
            } else if open.is_none() {
                open = Some(i);
            }
        }
        if let Some(from) = open {
            spans.push((at(from), 1.));
        }
        spans
    }

    /// How far the top of a bar is above the line `a`..`b` between its two
    /// lips; `side` points across it. None when the middle is no single rail:
    /// a gap between two things, or a place the engine calls impossible.
    fn bar(&mut self, a: Vec3, b: Vec3, side: Vec3) -> Option<f32> {
        let mut lifts = Vec::new();
        let mut clear = 0;
        for s in [0.2, 0.5, 0.8] {
            let p = a.lerp(b, s);
            let Some(z) = self.ground(p + Vec3::Z * 3., 4.5) else {
                continue;
            };
            lifts.push(z - p.z);
            let top = p.with_z(z);
            let surface = |me: &mut Self, sign: f32| {
                let from = top + side * (SIDE_PROBE * sign) + Vec3::Z * SIDE_REACH;
                me.hit(from, -Vec3::Z, 2. * SIDE_REACH)
            };
            let both = surface(self, 1.) && surface(self, -1.);
            let raised = top + side * SIDE_PROBE + Vec3::Z * SIDE_PROBE;
            if !both && !self.hit(raised, -side, 2. * SIDE_PROBE) {
                clear += 1;
            }
        }
        if lifts.len() < 3 || clear < 2 {
            return None;
        }
        lifts.sort_by(f32::total_cmp);
        Some(lifts[1])
    }

    /// The top of what `p` was drawn on: right there, or above it when `p` is
    /// on its side. None in the open air.
    fn onto(&mut self, p: Vec3, side: Vec3) -> Option<Vec3> {
        if let Some(z) = self.ground(p + Vec3::Z * 3., 6.) {
            return Some(p.with_z(z));
        }
        let touches = |me: &mut Self, d: Vec3| me.hit(p - d, d, 2.);
        if !touches(self, side) && !touches(self, side.cross(Vec3::Z)) {
            return None;
        }
        let mut best: Option<Vec3> = None;
        for d in [side, -side] {
            for off in [0.5, 1., 2., 4.] {
                let q = p + d * off;
                if let Some(z) = self.ground(q + Vec3::Z * SNAP, SNAP + 3.)
                    && best.is_none_or(|b| (z - p.z).abs() < (b.z - p.z).abs())
                {
                    best = Some(q.with_z(z));
                }
            }
        }
        best
    }

    /// The surface's edge from `p` (on it) along level `out`: how far, and its
    /// height there. None when it goes on past `SNAP` or runs into a wall.
    fn edge(&mut self, p: Vec3, out: Vec3) -> Option<(f32, f32)> {
        const STEP: f32 = 0.25;
        let mut z = p.z;
        for i in 1..=(SNAP / STEP) as usize {
            let at = i as f32 * STEP;
            let q = (p + out * at).with_z(z);
            // Down a rounded or tilted side, but not up a wall.
            match self.ground(q + Vec3::Z, 1.5) {
                Some(next) if next - z <= 0.5 => z = next,
                Some(_) => return None,
                None => return Some((at - STEP, z)),
            }
        }
        None
    }

    /// The highest surface straight below `from`, within `len`.
    fn ground(&mut self, from: Vec3, len: f32) -> Option<f32> {
        self.near(from, from - Vec3::Z * len);
        self.scratch
            .iter()
            .filter_map(|&i| ray_triangle(from, -Vec3::Z, len, &self.tris[i as usize]))
            .min_by(f32::total_cmp)
            .map(|t| from.z - t)
    }

    /// Whether the segment from `origin` along unit `dir` for `len` crosses
    /// any triangle, either side facing.
    fn hit(&mut self, origin: Vec3, dir: Vec3, len: f32) -> bool {
        self.near(origin, origin + dir * len);
        self.scratch
            .iter()
            .any(|&i| ray_triangle(origin, dir, len, &self.tris[i as usize]).is_some())
    }

    /// Fills `scratch` with the triangles in the cells between two points.
    fn near(&mut self, origin: Vec3, end: Vec3) {
        let (min, max) = (origin.min(end), origin.max(end));
        self.round = self.round.wrapping_add(1);
        if self.round == 0 {
            self.stamp.fill(0);
            self.round = 1;
        }
        self.scratch.clear();
        for x in cell_of(min.x)..=cell_of(max.x) {
            for y in cell_of(min.y)..=cell_of(max.y) {
                let Some(cell) = self.grid.cells.get(&(x, y)) else {
                    continue;
                };
                for &index in cell {
                    let seen = &mut self.stamp[index as usize];
                    if *seen != self.round {
                        *seen = self.round;
                        self.scratch.push(index);
                    }
                }
            }
        }
    }
}

/// Möller–Trumbore, both faces: how far along, for hits within `(0, len]`.
fn ray_triangle(origin: Vec3, dir: Vec3, len: f32, tri: &[Vec3; 3]) -> Option<f32> {
    let e1 = tri[1] - tri[0];
    let e2 = tri[2] - tri[0];
    let p = dir.cross(e2);
    let det = e1.dot(p);
    if det.abs() < 1e-8 {
        return None;
    }
    let inv = 1. / det;
    let s = origin - tri[0];
    let u = s.dot(p) * inv;
    if !(0. ..=1.).contains(&u) {
        return None;
    }
    let q = s.cross(e1);
    let v = dir.dot(q) * inv;
    if v < 0. || u + v > 1. {
        return None;
    }
    let t = e2.dot(q) * inv;
    (t > 1e-4 && t <= len).then_some(t)
}

/// Lips on one line and facing the same way, merged into maximal runs where
/// they overlap or touch.
fn merge_collinear(lips: Vec<Lip>) -> Vec<Lip> {
    type Line = (Vec3, Vec3, Vec3, Vec<(f32, f32)>);
    let mut lines: HashMap<([i32; 3], [i32; 3], i32), Line> = HashMap::new();
    for Lip { mut a, mut b, out } in lips {
        let mut d = (b - a).normalize_or_zero();
        if d == Vec3::ZERO {
            continue;
        }
        let flip =
            d.x < -1e-4 || (d.x.abs() <= 1e-4 && (d.y < -1e-4 || (d.y.abs() <= 1e-4 && d.z < 0.)));
        if flip {
            d = -d;
            std::mem::swap(&mut a, &mut b);
        }
        let o = a - d * a.dot(d);
        let k = (
            (d * 64.).to_array().map(|x| x.round() as i32),
            (o * 2.).to_array().map(|x| x.round() as i32),
            out.dot(d.cross(Vec3::Z)).round() as i32,
        );
        let line = lines.entry(k).or_insert((d, o, out, Vec::new()));
        line.3.push((a.dot(line.0), b.dot(line.0)));
    }
    let mut runs = Vec::new();
    for (d, o, out, mut spans) in lines.into_values() {
        spans.sort_by(|x, y| x.0.total_cmp(&y.0));
        let mut run = |(t0, t1): (f32, f32)| {
            runs.push(Lip {
                a: o + d * t0,
                b: o + d * t1,
                out,
            })
        };
        let mut current = spans[0];
        for &(t0, t1) in &spans[1..] {
            if t0 <= current.1 + 1.5 {
                current.1 = current.1.max(t1);
            } else {
                run(current);
                current = (t0, t1);
            }
        }
        run(current);
    }
    in_order(&mut runs);
    runs
}

/// Runs joined end to end into polylines through joints where exactly two
/// runs meet at a gentle turn.
fn chain(runs: Vec<(Vec3, Vec3)>) -> Vec<Vec<Vec3>> {
    let node = |v: Vec3| v.to_array().map(|x| x.round() as i32);
    let mut at: HashMap<[i32; 3], Vec<(usize, bool)>> = HashMap::new();
    for (i, (a, b)) in runs.iter().enumerate() {
        at.entry(node(*a)).or_default().push((i, false));
        at.entry(node(*b)).or_default().push((i, true));
    }
    let mut used = vec![false; runs.len()];
    let far = |i: usize, from_end: bool| if from_end { runs[i].0 } else { runs[i].1 };
    let near = |i: usize, from_end: bool| if from_end { runs[i].1 } else { runs[i].0 };
    // The run continuing a polyline at `joint`, arriving along `heading`.
    let next = |joint: Vec3, heading: Vec3, used: &[bool]| -> Option<(usize, bool)> {
        let there = at.get(&node(joint))?;
        if there.len() != 2 {
            return None;
        }
        let &(i, at_end) = there.iter().find(|(i, _)| !used[*i])?;
        let leave = (far(i, at_end) - near(i, at_end)).normalize_or_zero();
        (heading.dot(leave) >= MIN_TURN_COS).then_some((i, at_end))
    };
    let mut rails = Vec::new();
    for start in 0..runs.len() {
        if used[start] {
            continue;
        }
        used[start] = true;
        let (a, b) = runs[start];
        let mut points = std::collections::VecDeque::from([a, b]);
        // Forward from b, then backward from a.
        let mut tip = b;
        let mut heading = (b - a).normalize_or_zero();
        while let Some((i, at_end)) = next(tip, heading, &used) {
            used[i] = true;
            let to = far(i, at_end);
            heading = (to - tip).normalize_or_zero();
            tip = to;
            points.push_back(to);
        }
        let mut tip = a;
        let mut heading = (a - b).normalize_or_zero();
        while let Some((i, at_end)) = next(tip, heading, &used) {
            used[i] = true;
            let to = far(i, at_end);
            heading = (to - tip).normalize_or_zero();
            tip = to;
            points.push_front(to);
        }
        rails.push(points.into_iter().collect());
    }
    rails
}

#[cfg(test)]
mod tests {
    use super::*;

    fn quad(a: Vec3, b: Vec3, c: Vec3, d: Vec3) -> [[Vec3; 3]; 2] {
        [[a, b, c], [a, c, d]]
    }

    fn block(min: Vec3, max: Vec3) -> Vec<[Vec3; 3]> {
        let v = |x: u8, y: u8, z: u8| {
            let pick = |i: u8, lo: f32, hi: f32| if i == 0 { lo } else { hi };
            Vec3::new(
                pick(x, min.x, max.x),
                pick(y, min.y, max.y),
                pick(z, min.z, max.z),
            )
        };
        [
            quad(v(0, 0, 1), v(1, 0, 1), v(1, 1, 1), v(0, 1, 1)),
            quad(v(0, 0, 0), v(0, 1, 0), v(1, 1, 0), v(1, 0, 0)),
            quad(v(0, 0, 0), v(1, 0, 0), v(1, 0, 1), v(0, 0, 1)),
            quad(v(0, 1, 0), v(0, 1, 1), v(1, 1, 1), v(1, 1, 0)),
            quad(v(0, 0, 0), v(0, 0, 1), v(0, 1, 1), v(0, 1, 0)),
            quad(v(1, 0, 0), v(1, 1, 0), v(1, 1, 1), v(1, 0, 1)),
        ]
        .concat()
    }

    fn floor() -> Vec<[Vec3; 3]> {
        block(Vec3::new(-1024., -1024., -16.), Vec3::new(1024., 1024., 0.))
    }

    /// A handrail along y like infinity_pools' railing_256: a bar with a
    /// rounded top 7 units wide, a lower bar and a post at either end.
    fn railing() -> Vec<[Vec3; 3]> {
        let mut tris = floor();
        let (y0, y1) = (-128., 128.);
        let profile = [
            (-3.5, 36.),
            (3.5, 36.),
            (3.5, 38.5),
            (2.9, 39.6),
            (0., 40.),
            (-2.9, 39.6),
            (-3.5, 38.5),
        ];
        for i in 0..profile.len() {
            let ((x0, z0), (x1, z1)) = (profile[i], profile[(i + 1) % profile.len()]);
            tris.extend(quad(
                Vec3::new(x0, y0, z0),
                Vec3::new(x1, y0, z1),
                Vec3::new(x1, y1, z1),
                Vec3::new(x0, y1, z0),
            ));
        }
        // Counterclockwise from outside, as the finder takes them.
        for tri in tris.iter_mut().skip(12) {
            let n = (tri[1] - tri[0]).cross(tri[2] - tri[0]);
            let out = (tri[0] + tri[1] + tri[2]) / 3. - Vec3::new(0., 0., 38.);
            if n.x * out.x + n.z * out.z < 0. {
                tri.swap(1, 2);
            }
        }
        tris.extend(block(Vec3::new(-2., -128., 24.), Vec3::new(2., 128., 28.)));
        for y in [-128., 124.] {
            tris.extend(block(Vec3::new(-2., y, 0.), Vec3::new(2., y + 4., 36.)));
        }
        tris
    }

    /// The rails over the floor's own edges, which every test here has.
    fn raised(rails: Vec<Vec<Vec3>>) -> Vec<Vec<Vec3>> {
        rails
            .into_iter()
            .filter(|r| r.iter().all(|p| p.z > 1.))
            .collect()
    }

    #[test]
    fn a_handrail_is_one_rail_down_the_middle_of_its_top() {
        let rails = raised(find(&railing()).0);
        assert_eq!(rails.len(), 1, "{rails:?}");
        for p in &rails[0] {
            assert!(p.x.abs() < 0.2 && (p.z - 40.).abs() < 0.3, "{p}");
        }
        assert!(polyline_len(&rails[0]) > 250.);
    }

    #[test]
    fn a_bench_keeps_both_its_edges() {
        let mut tris = floor();
        tris.extend(block(Vec3::new(-10., -64., 0.), Vec3::new(10., 64., 18.)));
        let mut xs: Vec<f32> = raised(find(&tris).0)
            .iter()
            .filter(|r| polyline_len(r) > 100.)
            .map(|r| r[0].x)
            .collect();
        xs.sort_by(f32::total_cmp);
        assert_eq!(xs, [-10., 10.]);
    }

    #[test]
    fn two_bars_side_by_side_stay_two_rails() {
        let mut tris = floor();
        for x in [0., 8.] {
            tris.extend(block(Vec3::new(x, -64., 0.), Vec3::new(x + 2., 64., 30.)));
        }
        let mut xs: Vec<f32> = raised(find(&tris).0)
            .iter()
            .filter(|r| polyline_len(r) > 100.)
            .map(|r| r[0].x)
            .collect();
        xs.sort_by(f32::total_cmp);
        assert_eq!(xs, [1., 9.]);
    }

    #[test]
    fn a_long_ledge_survives_what_stands_on_part_of_it() {
        let mut tris = floor();
        tris.extend(block(Vec3::new(-512., 0., 0.), Vec3::new(512., 64., 18.)));
        // Over the middle and the quarter points, where the edge is sampled.
        for x in [-256., 0., 256.] {
            tris.extend(block(
                Vec3::new(x - 1., 0., 30.),
                Vec3::new(x + 1., 8., 34.),
            ));
        }
        let front = |tris: &[[Vec3; 3]]| -> f32 {
            let on = |p: &Vec3| p.y.abs() < 0.1 && (p.z - 18.).abs() < 0.1;
            raised(find(tris).0)
                .iter()
                .filter(|r| r.iter().all(on))
                .map(|r| polyline_len(r))
                .sum()
        };
        assert_eq!(front(&tris), 1024.);
        // A bench's worth of it covered: only that stretch goes.
        tris.extend(block(Vec3::new(100., 0., 30.), Vec3::new(300., 8., 34.)));
        assert!((700. ..=860.).contains(&front(&tris)), "{}", front(&tris));
    }

    #[test]
    fn a_drawn_rail_goes_to_the_middle_of_a_bar() {
        let line = [Vec3::new(2.5, -100., 39.7), Vec3::new(-1.5, 100., 39.9)];
        let (moved, how) = snap(&railing(), &line);
        assert_eq!(how, Snapped::Bar);
        for p in moved {
            assert!(p.x.abs() < 0.6 && (p.z - 40.).abs() < 0.3, "{p}");
        }
    }

    #[test]
    fn a_drawn_rail_goes_to_the_nearest_edge_of_a_ledge() {
        let mut tris = floor();
        tris.extend(block(Vec3::new(-128., 0., 0.), Vec3::new(128., 64., 18.)));
        // On the top, and on the ledge's front.
        for (y, z) in [(9., 18.), (0., 10.)] {
            let (moved, how) = snap(&tris, &[Vec3::new(-90., y, z), Vec3::new(90., y, z)]);
            assert_eq!(how, Snapped::Edge, "drawn at {y} {z}");
            for p in moved {
                assert!(p.y.abs() < 0.6 && (p.z - 18.).abs() < 0.1, "{p}");
            }
        }
    }

    #[test]
    fn a_drawn_rail_with_no_edge_near_says_so() {
        let line = [Vec3::new(-90., 0., 0.), Vec3::new(90., 0., 0.)];
        assert_eq!(snap(&floor(), &line), (line.to_vec(), Snapped::TooFar));
        let air = line.map(|p| p + Vec3::Z * 50.);
        assert_eq!(snap(&floor(), &air), (air.to_vec(), Snapped::Air));
    }
}
