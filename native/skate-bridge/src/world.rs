//! Turns Source collision (Z up, inches) into what a Skate session rides:
//! triangles and grind rails in Skate space.

use std::collections::HashSet;

use glam::Vec3;

use crate::surfaces::Fitted;
use crate::{collision, rails};

/// Collision ready for `Session::new` or `CollisionBuilder::build`.
pub struct World {
    pub triangles: Vec<[[f32; 3]; 3]>,
    /// Grind rails, each a polyline of two or more points.
    pub rails: Vec<Vec<[f32; 3]>>,
    pub census: rails::RailCensus,
    /// A line about each rail the player drew.
    pub notes: Vec<String>,
}

/// Source collision triangles plus brushes given as planes. Triangles must be
/// wound counterclockwise seen from outside; degenerate and duplicate faces
/// are dropped.
pub fn build(triangles: &[[Vec3; 3]], brushes: &[Vec<[f32; 4]>]) -> World {
    finish(&collect(triangles, brushes), &Fitted::default())
}

/// The map's solid faces as triangles (Source units), brushes cut into
/// faces, slivers and duplicates dropped: what the players' surface fixes
/// are fitted to and applied over.
pub fn collect(triangles: &[[Vec3; 3]], brushes: &[Vec<[f32; 4]>]) -> Vec<[Vec3; 3]> {
    let mut out = Vec::<[Vec3; 3]>::new();
    let mut push = |p: [Vec3; 3]| {
        if usable(&p) {
            out.push(p);
        }
    };
    for tri in triangles {
        push(*tri);
    }
    for planes in brushes {
        for face in collision::brush_faces(planes) {
            for i in 1..face.len() - 1 {
                push([face[0], face[i], face[i + 1]]);
            }
        }
    }
    dedupe(&mut out);
    out
}

/// Corners closer than this are meant to be one. infinity_pools' stair
/// handrails meet a quarter unit off.
const JOIN: f32 = 0.3;

/// Models set end to end by hand rarely line up exactly, and the end wall of
/// the higher one stands over the seam: too low to see, but a board grinding
/// a handrail at speed trips on it. Corners almost at one spot move together,
/// so the end walls face each other exactly and `drop_internal` takes them.
/// No triangle collapses or turns for it.
fn join_corners(tris: &mut Vec<[Vec3; 3]>) {
    use std::collections::{HashMap, HashSet};
    let mut ids = HashMap::<[u32; 3], usize>::new();
    let mut points = Vec::<Vec3>::new();
    let corners: Vec<[usize; 3]> = tris
        .iter()
        .map(|t| {
            t.map(|p| {
                // Adding zero makes -0 and 0 one key.
                *ids.entry((p + Vec3::ZERO).to_array().map(f32::to_bits))
                    .or_insert_with(|| {
                        points.push(p);
                        points.len() - 1
                    })
            })
        })
        .collect();
    let mut sides = HashSet::<(usize, usize)>::new();
    for c in &corners {
        for k in 0..3 {
            sides.insert((c[k], c[(k + 1) % 3]));
            sides.insert((c[(k + 1) % 3], c[k]));
        }
    }
    let cell = |p: Vec3| (p / JOIN).floor().as_ivec3().to_array();
    let mut kept = HashMap::<[i32; 3], Vec<usize>>::new();
    let mut to: Vec<usize> = (0..points.len()).collect();
    for i in 0..points.len() {
        let c = cell(points[i]);
        let mut best: Option<(f32, usize)> = None;
        for x in -1..=1 {
            for y in -1..=1 {
                for z in -1..=1 {
                    let near = kept.get(&[c[0] + x, c[1] + y, c[2] + z]);
                    for &j in near.into_iter().flatten() {
                        let d = points[i].distance(points[j]);
                        if d <= JOIN && best.is_none_or(|b| d < b.0) && !sides.contains(&(i, j)) {
                            best = Some((d, j));
                        }
                    }
                }
            }
        }
        match best {
            Some((_, j)) => to[i] = j,
            None => kept.entry(c).or_default().push(i),
        }
    }
    // Whatever would collapse or turn a triangle stays where it was. Putting
    // one corner back can spoil a neighbour, so until nothing changes.
    let normal = |a: Vec3, b: Vec3, c: Vec3| (b - a).cross(c - a).normalize_or_zero();
    loop {
        let mut undone = false;
        for c in &corners {
            if c.iter().all(|&i| to[i] == i) {
                continue;
            }
            let [a, b, d] = c.map(|i| points[i]);
            let moved = c.map(|i| points[to[i]]);
            if !usable(&moved) || normal(a, b, d).dot(normal(moved[0], moved[1], moved[2])) < 0.98 {
                for &i in c {
                    undone |= to[i] != i;
                    to[i] = i;
                }
            }
        }
        if !undone {
            break;
        }
    }
    for (t, c) in tris.iter_mut().zip(&corners) {
        *t = c.map(|i| points[to[i]]);
    }
}

/// Faces that sit exactly against an opposite-facing face are inside the
/// solid, not on it: where separate brushes or models meet (a pipe built from
/// wedges, floor tiles side by side) each leaves a wall at the seam. Left in,
/// the engine's edge logic sees the wall's top edge under every seam and
/// pushes a rolling wheel back with a sideways normal. A face goes only when
/// opposite-facing faces on its plane cover all of it: a wall that is only
/// partly buried stays whole. Slab cuts under a curved ramp, tilted only a
/// little from flat, go too: a wheel near the surface felt them as extra
/// contacts and the skater's ground normal swung toward them. The rails are
/// found before this, on the faces as compiled.
fn drop_internal(tris: &mut Vec<[Vec3; 3]>) {
    const CELL: f32 = 64.;
    const FAR: usize = 4096;
    let normal = |t: &[Vec3; 3]| (t[1] - t[0]).cross(t[2] - t[0]).normalize_or_zero();
    let normals: Vec<Vec3> = tris.iter().map(normal).collect();
    let cell = |v: f32| (v / CELL).floor() as i32;
    let span = |t: &[Vec3; 3]| {
        let lo = t[0].min(t[1]).min(t[2]) - Vec3::splat(0.2);
        let hi = t[0].max(t[1]).max(t[2]) + Vec3::splat(0.2);
        (
            (cell(lo.x), cell(lo.y), cell(lo.z)),
            (cell(hi.x), cell(hi.y), cell(hi.z)),
        )
    };
    let cells = |a: (i32, i32, i32), b: (i32, i32, i32)| {
        (b.0 - a.0 + 1) as usize * (b.1 - a.1 + 1) as usize * (b.2 - a.2 + 1) as usize
    };
    let mut grid = std::collections::HashMap::<(i32, i32, i32), Vec<u32>>::new();
    let mut big = Vec::<u32>::new();
    for (i, t) in tris.iter().enumerate() {
        if normals[i] == Vec3::ZERO {
            continue;
        }
        let (a, b) = span(t);
        if cells(a, b) > FAR {
            big.push(i as u32);
            continue;
        }
        for x in a.0..=b.0 {
            for y in a.1..=b.1 {
                for z in a.2..=b.2 {
                    grid.entry((x, y, z)).or_default().push(i as u32);
                }
            }
        }
    }
    let area = |poly: &[Vec3]| -> f32 {
        (1..poly.len().max(1) - 1)
            .map(|m| (poly[m] - poly[0]).cross(poly[m + 1] - poly[0]).length())
            .sum::<f32>()
            * 0.5
    };
    // What is left of the convex `poly` outside the triangle `u`, on the
    // plane they share, as convex pieces added to `left`.
    let outside = |poly: Vec<Vec3>, u: &[Vec3; 3], n: Vec3, left: &mut Vec<Vec<Vec3>>| {
        let mut rest = poly.clone();
        let mut cut = Vec::new();
        for k in 0..3 {
            let (a, b) = (u[k], u[(k + 1) % 3]);
            let along = (b - a).normalize_or_zero();
            let side = |p: Vec3| along.cross(p - a).dot(n);
            let (mut within, mut beyond) = (Vec::new(), Vec::new());
            for m in 0..rest.len() {
                let (p, q) = (rest[m], rest[(m + 1) % rest.len()]);
                let (dp, dq) = (side(p), side(q));
                if dp >= 0. {
                    within.push(p);
                } else {
                    beyond.push(p);
                }
                if (dp >= 0.) != (dq >= 0.) {
                    let x = p + (q - p) * (dp / (dp - dq));
                    within.push(x);
                    beyond.push(x);
                }
            }
            if beyond.len() >= 3 {
                cut.push(beyond);
            }
            rest = within;
            if rest.len() < 3 {
                // Clear of the triangle altogether: whole again.
                left.push(poly);
                return;
            }
        }
        left.extend(cut);
    };
    // Whether a leftover is a real gap and not rounding along an edge.
    let gap = |poly: &[Vec3]| {
        let longest = (0..poly.len())
            .flat_map(|i| (0..i).map(move |j| (i, j)))
            .map(|(i, j)| poly[i].distance(poly[j]))
            .fold(0., f32::max);
        area(poly) > 0.25 * longest
    };
    let mut stamp = vec![u32::MAX; tris.len()];
    let mut drop = vec![false; tris.len()];
    for i in 0..tris.len() {
        let t = &tris[i];
        if normals[i] == Vec3::ZERO {
            continue;
        }
        let (a, b) = span(t);
        if cells(a, b) > FAR {
            continue;
        }
        let whole = (t[1] - t[0]).cross(t[2] - t[0]).length() * 0.5;
        // Covering faces may lie over each other (blocks that overlap), so
        // their areas can't be summed: each takes its part out of what the
        // ones before it left bare.
        let mut left = vec![t.to_vec()];
        let mut visit = |j: usize| {
            if left.is_empty() || j == i || stamp[j] == i as u32 {
                return;
            }
            stamp[j] = i as u32;
            let (n, u) = (normals[j], &tris[j]);
            if n.dot(normals[i]) > -0.999 || t.iter().any(|v| (*v - u[0]).dot(n).abs() > 0.1) {
                return;
            }
            for poly in std::mem::take(&mut left) {
                outside(poly, u, n, &mut left);
            }
        };
        for x in a.0..=b.0 {
            for y in a.1..=b.1 {
                for z in a.2..=b.2 {
                    for &j in grid.get(&(x, y, z)).into_iter().flatten() {
                        visit(j as usize);
                    }
                }
            }
        }
        for &j in &big {
            visit(j as usize);
        }
        let bare: f32 = left.iter().map(|p| area(p)).sum();
        drop[i] = bare <= whole * 0.005 && !left.iter().any(|p| gap(p));
    }
    let mut i = 0;
    tris.retain(|_| {
        i += 1;
        !drop[i - 1]
    });
}

fn dedupe(out: &mut Vec<[Vec3; 3]>) {
    let mut seen = HashSet::new();
    out.retain(|p| {
        let mut k = p.map(|v| v.to_array().map(|x| (x * 8.).round() as i32));
        k.sort();
        seen.insert(k)
    });
}

/// `collect`'s triangles with the players' surface fixes applied, and the
/// rails found on the result.
pub fn finish(collected: &[[Vec3; 3]], fixes: &Fitted) -> World {
    let mut fixed;
    let out: &[[Vec3; 3]] = if fixes.edits_triangles() {
        fixed = collected.to_vec();
        fixes.apply(&mut fixed);
        fixes.lay(&mut fixed);
        fixed.retain(usable);
        dedupe(&mut fixed);
        &fixed
    } else {
        collected
    };
    let (found, census) = rails::find(out);
    let (drawn, notes) = fixes.snapped(out);
    let mut all_rails: Vec<Vec<[f32; 3]>> = drawn
        .iter()
        .map(|rail| {
            rail.iter()
                .map(|p| collision::to_skate(*p).to_array())
                .collect()
        })
        .collect();
    let room = u16::MAX as usize - all_rails.len().min(u16::MAX as usize);
    all_rails.extend(found.into_iter().take(room).map(|rail| {
        rail.into_iter()
            .map(|p| collision::to_skate(p).to_array())
            .collect()
    }));
    // Ramps at small steps go in after the rails are found, so they hide none.
    let ramps = if fixes.lip() > 0. {
        let mut ramps = crate::surfaces::lips(out, fixes.lip());
        ramps.retain(usable);
        ramps
    } else {
        Vec::new()
    };
    // The rails were found on the faces as compiled, which the finder reads
    // right; what the board rides has the buried walls taken out.
    let mut ridden = out.to_vec();
    drop_internal(&mut ridden);
    World {
        triangles: ridden
            .iter()
            .chain(&ramps)
            .map(|p| p.map(|v| collision::to_skate(v).to_array()))
            .collect(),
        rails: all_rails,
        census,
        notes,
    }
}

/// Tiny or needle-thin triangles give the contact solver normals it can't
/// trust, so they go.
fn usable(p: &[Vec3; 3]) -> bool {
    let cross = (p[1] - p[0]).cross(p[2] - p[0]).length();
    let longest = [p[1] - p[0], p[2] - p[1], p[0] - p[2]]
        .iter()
        .map(|e| e.length_squared())
        .fold(0., f32::max);
    p.iter().all(|v| v.is_finite()) && cross > 0.03 && cross > 1e-3 * longest
}

/// Collision for objects added on top of a built map, such as the props
/// players spawn: their triangles and the rails on them, in Skate space.
pub struct Extra {
    pub triangles: Vec<[[f32; 3]; 3]>,
    pub rails: Vec<Vec<[f32; 3]>>,
    /// The rails the player drew, fitted again now that the objects are there
    /// to draw on, and a line about each. They take the place of the first
    /// rails of the [`World`]. Empty with no objects.
    pub drawn: Vec<Vec<[f32; 3]>>,
    pub notes: Vec<String>,
}

/// `extra` (Source units, counterclockwise from outside) laid over `map`, the
/// triangles of a built [`World`]. Rails grow only on the extra objects; the
/// map is there so a prop standing on the floor doesn't count its bottom
/// edges as lips.
pub fn extra(map: &[[[f32; 3]; 3]], extra: &[[Vec3; 3]], fixes: &Fitted) -> Extra {
    let mut tris: Vec<[Vec3; 3]> = extra.iter().copied().filter(usable).collect();
    join_corners(&mut tris);
    if fixes.edits_triangles() {
        fixes.apply(&mut tris);
        tris.retain(usable);
    }
    let own = tris.len();
    if own == 0 {
        return Extra {
            triangles: Vec::new(),
            rails: Vec::new(),
            drawn: Vec::new(),
            notes: Vec::new(),
        };
    }
    tris.extend(
        map.iter()
            .map(|t| t.map(|v| collision::from_skate(Vec3::from_array(v)))),
    );
    let (found, _) = rails::find_among(&tris, own);
    let (drawn, notes) = fixes.snapped(&tris);
    tris.truncate(own);
    drop_internal(&mut tris);
    let skate = |rails: Vec<Vec<Vec3>>| -> Vec<Vec<[f32; 3]>> {
        let point = |p: Vec3| collision::to_skate(p).to_array();
        rails
            .into_iter()
            .map(|rail| rail.into_iter().map(point).collect())
            .collect()
    };
    Extra {
        triangles: tris
            .into_iter()
            .map(|p| p.map(|v| collision::to_skate(v).to_array()))
            .collect(),
        rails: skate(found),
        drawn: skate(drawn),
        notes,
    }
}

/// An axis-aligned box brush, `min..max` in Source units.
pub fn box_brush(min: Vec3, max: Vec3) -> Vec<[f32; 4]> {
    vec![
        [1., 0., 0., max.x],
        [-1., 0., 0., -min.x],
        [0., 1., 0., max.y],
        [0., -1., 0., -min.y],
        [0., 0., 1., max.z],
        [0., 0., -1., -min.z],
    ]
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::surfaces::{Kind, Region, Surfaces};

    #[test]
    fn ledge_on_a_floor_grows_rails_on_its_top_edges() {
        let world = build(
            &[],
            &[
                box_brush(Vec3::new(-1024., -1024., -16.), Vec3::new(1024., 1024., 0.)),
                box_brush(Vec3::new(-128., -16., 0.), Vec3::new(128., 16., 16.)),
            ],
        );
        assert!(!world.triangles.is_empty());
        // The ledge's two long top edges are lips; the floor's outer edges are too.
        let ledge_rails = world
            .rails
            .iter()
            .filter(|r| r.iter().all(|p| (p[1] - 16. * 0.0254).abs() < 1e-3))
            .count();
        assert!(ledge_rails >= 2, "found {} ledge rails", ledge_rails);
    }

    #[test]
    fn the_same_map_gives_the_same_rails_every_time() {
        let brushes: Vec<_> = (0..6)
            .map(|i| {
                let x = i as f32 * 160.;
                box_brush(
                    Vec3::new(x, 0., 0.),
                    Vec3::new(x + 128., 48. + i as f32 * 8., 16.),
                )
            })
            .collect();
        let first = build(&[], &brushes).rails;
        assert!(!first.is_empty());
        for _ in 0..8 {
            assert_eq!(build(&[], &brushes).rails, first);
        }
    }

    #[test]
    fn a_wall_only_partly_buried_stays_whole() {
        // A tall block beside a short one: the short block's wall is buried
        // against the tall one, the part of the tall wall above it is not.
        let tall = box_brush(Vec3::new(0., 0., 0.), Vec3::new(64., 64., 128.));
        let short = box_brush(Vec3::new(64., 0., 0.), Vec3::new(128., 64., 32.));
        let out: Vec<[Vec3; 3]> = build(&[], &[tall, short])
            .triangles
            .iter()
            .map(|t| t.map(|v| collision::from_skate(Vec3::from_array(v))))
            .collect();
        let tall_wall = out.iter().any(|t| {
            let n = (t[1] - t[0]).cross(t[2] - t[0]).normalize();
            n.x > 0.99 && t.iter().all(|v| (v.x - 64.).abs() < 1e-3) && t.iter().any(|v| v.z > 100.)
        });
        assert!(
            tall_wall,
            "the part of the tall wall above the short block must stay"
        );
    }

    #[test]
    fn blocks_that_overlap_under_a_floor_dont_bury_it_twice() {
        // The landing in gm_infinity_pools: stairs made of blocks that share
        // space stand on part of the floor. The overlap was counted twice, so
        // the floor passed for covered and the skater fell out of the map.
        let floor = box_brush(Vec3::new(0., 0., -16.), Vec3::new(256., 256., 0.));
        let step = box_brush(Vec3::new(96., 0., 0.), Vec3::new(256., 256., 16.));
        let step2 = box_brush(Vec3::new(97., 0., 0.), Vec3::new(256., 256., 32.));
        let step3 = box_brush(Vec3::new(98., 0., 0.), Vec3::new(256., 256., 48.));
        let out: Vec<[Vec3; 3]> = build(&[], &[floor, step, step2, step3])
            .triangles
            .iter()
            .map(|t| t.map(|v| collision::from_skate(Vec3::from_array(v))))
            .collect();
        let over = |x: f32, y: f32| {
            out.iter().any(|t| {
                let n = (t[1] - t[0]).cross(t[2] - t[0]);
                let p = Vec3::new(x, y, 0.);
                n.z > 0.
                    && t.iter().all(|v| v.z.abs() < 0.01)
                    && (0..3).all(|i| (t[(i + 1) % 3] - t[i]).cross(p - t[i]).z >= -0.01)
            })
        };
        for x in [8., 48., 90.] {
            for y in [8., 128., 248.] {
                assert!(over(x, y), "no floor at {x} {y}");
            }
        }
        // And one that really is covered, by several blocks, still goes.
        let a = box_brush(Vec3::new(0., 0., -16.), Vec3::new(64., 64., 0.));
        let b = box_brush(Vec3::new(0., 0., 0.), Vec3::new(40., 64., 16.));
        let c = box_brush(Vec3::new(30., 0., 0.), Vec3::new(64., 64., 24.));
        let inside = build(&[], &[a, b, c])
            .triangles
            .iter()
            .filter(|t| t.iter().all(|v| v[1].abs() < 1e-4))
            .count();
        assert_eq!(inside, 0, "a floor wholly under other blocks is buried");
    }

    #[test]
    fn walls_between_touching_brushes_go_but_floors_stay() {
        let a = box_brush(Vec3::new(0., 0., 0.), Vec3::new(64., 64., 64.));
        let b = box_brush(Vec3::new(64., 0., 0.), Vec3::new(128., 64., 64.));
        let one = build(&[], &[a.clone()]).triangles.len();
        let both: Vec<[Vec3; 3]> = build(&[], &[a, b])
            .triangles
            .iter()
            .map(|t| t.map(|v| collision::from_skate(Vec3::from_array(v))))
            .collect();
        // Each box is 12 triangles; the two touching walls (4) are gone.
        assert_eq!(one, 12);
        assert_eq!(both.len(), 24 - 4);
        assert!(both.iter().all(|t| {
            let n = (t[1] - t[0]).cross(t[2] - t[0]).normalize();
            !(n.x.abs() > 0.99 && t.iter().all(|v| (v.x - 64.).abs() < 1e-3))
        }));
    }

    fn ledge_map() -> Vec<[Vec3; 3]> {
        collect(
            &[],
            &[
                box_brush(Vec3::new(-1024., -1024., -16.), Vec3::new(1024., 1024., 0.)),
                box_brush(Vec3::new(-40., -16., 0.), Vec3::new(40., 16., 4.)),
            ],
        )
    }

    fn ledge_rails(world: &World) -> usize {
        world
            .rails
            .iter()
            .filter(|r| r.iter().all(|p| (p[1] - 4. * 0.0254).abs() < 1e-3))
            .count()
    }

    #[test]
    fn a_four_unit_lip_is_a_rail_until_the_player_flattens_it() {
        let map = ledge_map();
        assert!(ledge_rails(&finish(&map, &Fitted::default())) >= 2);
        let fixes = Surfaces {
            regions: vec![Region {
                kind: Kind::Flat,
                center: Vec3::new(0., 0., 1.),
                normal: Vec3::Z,
                radius: 200.,
                band: 6.,
            }],
            rails: vec![],
            ramps: vec![],
            ..Default::default()
        }
        .fit(&map);
        let world = finish(&map, &fixes);
        assert_eq!(ledge_rails(&world), 0);
        // The floor is still there, now with no step in it.
        assert!(!world.triangles.is_empty());
    }

    #[test]
    fn ignoring_the_ledge_removes_it_and_a_drawn_rail_is_added() {
        let map = ledge_map();
        let fixes = Surfaces {
            regions: vec![Region {
                kind: Kind::Ignore,
                center: Vec3::new(0., 0., 1.),
                normal: Vec3::Z,
                radius: 60.,
                band: 6.,
            }],
            rails: vec![vec![Vec3::new(0., 100., 5.), Vec3::new(100., 100., 5.)]],
            ..Default::default()
        }
        .fit(&map);
        let world = finish(&map, &fixes);
        assert_eq!(ledge_rails(&world), 0);
        // The drawn rail comes first.
        assert_eq!(world.rails[0].len(), 2);
        assert!((world.rails[0][0][1] - 5. * 0.0254).abs() < 1e-5);
    }

    #[test]
    fn small_steps_get_a_ramp_only_when_asked_and_nothing_is_taken_away() {
        // Two floors 2 units out of line, as two brushes that meet.
        let map = collect(
            &[],
            &[
                box_brush(Vec3::new(-512., -512., -16.), Vec3::new(0., 512., 0.)),
                box_brush(Vec3::new(0., -512., -16.), Vec3::new(512., 512., 2.)),
            ],
        );
        let plain = finish(&map, &Fitted::default());
        let fixes = Surfaces {
            lip: 3.,
            ..Default::default()
        }
        .fit(&map);
        let ramped = finish(&map, &fixes);
        assert!(ramped.triangles.len() > plain.triangles.len());
        assert_eq!(
            &ramped.triangles[..plain.triangles.len()],
            &plain.triangles[..]
        );
        let sorted = |w: &World| {
            let mut rails: Vec<String> = w.rails.iter().map(|r| format!("{r:?}")).collect();
            rails.sort();
            rails
        };
        assert_eq!(sorted(&ramped), sorted(&plain));
        for t in &ramped.triangles[plain.triangles.len()..] {
            let n = (glam::Vec3::from_array(t[1]) - glam::Vec3::from_array(t[0]))
                .cross(glam::Vec3::from_array(t[2]) - glam::Vec3::from_array(t[0]))
                .normalize();
            // Faces the way the step does and leans back: up, not under.
            assert!(n.y > 0.3 && n.y < 0.95, "{n:?}");
            // Never below the lower floor.
            assert!(t.iter().all(|p| p[1] >= -0.001));
        }
        // A step taller than asked for gets none.
        let tall = Surfaces {
            lip: 1.,
            ..Default::default()
        }
        .fit(&map);
        assert_eq!(finish(&map, &tall).triangles.len(), plain.triangles.len());
    }

    #[test]
    fn drops_needle_thin_and_tiny_triangles() {
        let keep = [Vec3::ZERO, Vec3::new(64., 0., 0.), Vec3::new(0., 64., 0.)];
        let needle = [
            Vec3::ZERO,
            Vec3::new(512., 0., 0.),
            Vec3::new(256., 0.01, 0.),
        ];
        let tiny = [Vec3::ZERO, Vec3::new(0.1, 0., 0.), Vec3::new(0., 0.1, 0.)];
        let world = build(&[keep, needle, tiny], &[]);
        assert_eq!(world.triangles.len(), 1);
    }

    /// A box's triangles, counterclockwise from outside.
    fn box_tris(min: Vec3, max: Vec3) -> Vec<[Vec3; 3]> {
        let mut out = Vec::new();
        for face in collision::brush_faces(&box_brush(min, max)) {
            for i in 1..face.len() - 1 {
                out.push([face[0], face[i], face[i + 1]]);
            }
        }
        out
    }

    #[test]
    fn a_crate_on_the_floor_is_solid_and_grows_rails_only_on_top() {
        let map = build(
            &[],
            &[box_brush(
                Vec3::new(-1024., -1024., -16.),
                Vec3::new(1024., 1024., 0.),
            )],
        );
        let crate_ = box_tris(Vec3::new(-64., -16., 0.), Vec3::new(64., 16., 32.));
        let extra = extra(&map.triangles, &crate_, &Fitted::default());
        assert_eq!(extra.triangles.len(), crate_.len());
        assert!(extra.rails.len() >= 2, "found {} rails", extra.rails.len());
        for rail in &extra.rails {
            for p in rail {
                assert!(
                    (p[1] - 32. * 0.0254).abs() < 1e-3,
                    "rail point {:?} isn't on the top",
                    p
                );
            }
        }
    }

    #[test]
    fn nothing_extra_is_nothing() {
        let extra = extra(&[], &[], &Fitted::default());
        assert!(extra.triangles.is_empty() && extra.rails.is_empty());
    }

    #[test]
    fn flat_floor_alone_has_no_rails_inside() {
        let world = build(
            &[],
            &[box_brush(
                Vec3::new(-512., -512., -16.),
                Vec3::new(512., 512., 0.),
            )],
        );
        // Only the floor's own perimeter may count as lips.
        for rail in &world.rails {
            for p in rail {
                let on_edge = (p[0].abs() - 512. * 0.0254).abs() < 1e-3
                    || (p[2].abs() - 512. * 0.0254).abs() < 1e-3;
                assert!(on_edge, "rail point {:?} is inside the floor", p);
            }
        }
    }

    #[test]
    fn a_rail_drawn_on_a_prop_goes_to_its_edge() {
        let map = collect(
            &[],
            &[box_brush(
                Vec3::new(-1024., -1024., -16.),
                Vec3::new(1024., 1024., 0.),
            )],
        );
        let mut prop = Vec::new();
        let ledge = box_brush(Vec3::new(-128., 0., 0.), Vec3::new(128., 64., 18.));
        for face in collision::brush_faces(&ledge) {
            for i in 1..face.len() - 1 {
                prop.push([face[0], face[i], face[i + 1]]);
            }
        }
        let mut surfaces = Surfaces::default();
        surfaces.rails = vec![vec![Vec3::new(-90., 9., 18.), Vec3::new(90., 9., 18.)]];
        let fixes = surfaces.fit(&map);
        let world = finish(&map, &fixes);
        assert!(world.notes[0].starts_with("rail 1 at (-90 9 18): as you drew it"));
        let extra = extra(&world.triangles, &prop, &fixes);
        assert!(
            extra.notes[0].ends_with("on the nearest edge"),
            "{:?}",
            extra.notes
        );
        assert_eq!(extra.drawn.len(), 1);
        for p in &extra.drawn[0] {
            let p = collision::from_skate(Vec3::from_array(*p));
            assert!(p.y.abs() < 0.6 && (p.z - 18.).abs() < 0.1, "{p}");
        }
    }

    fn faces(planes: &[[f32; 4]]) -> Vec<[Vec3; 3]> {
        collision::brush_faces(planes)
            .iter()
            .flat_map(|f| (1..f.len() - 1).map(|i| [f[0], f[i], f[i + 1]]))
            .collect()
    }

    #[test]
    fn rails_set_end_to_end_have_no_wall_at_the_seam() {
        // infinity_pools' handrails: the next one sits a quarter unit lower.
        let mut bars = faces(&box_brush(Vec3::new(0., 0., 36.), Vec3::new(64., 7., 40.)));
        let next = box_brush(Vec3::new(64., 0., 35.75), Vec3::new(128., 7., 39.75));
        bars.extend(faces(&next));
        let extra = extra(&[], &bars, &Fitted::default());
        for t in &extra.triangles {
            let p = t.map(|v| collision::from_skate(Vec3::from_array(v)));
            assert!(
                !p.iter().all(|v| (v.x - 64.).abs() < 0.1),
                "a wall at {p:?}"
            );
        }
        assert_eq!(extra.triangles.len(), 20);
    }

    #[test]
    fn joining_corners_leaves_thin_things_alone() {
        let mut sheet = faces(&box_brush(Vec3::ZERO, Vec3::new(64., 64., 0.2)));
        let before = sheet.clone();
        join_corners(&mut sheet);
        assert_eq!(sheet, before);
        // A step big enough to be meant stays.
        let mut step = faces(&box_brush(Vec3::ZERO, Vec3::new(64., 64., 8.)));
        step.extend(faces(&box_brush(
            Vec3::new(64., 0., 0.),
            Vec3::new(128., 64., 9.),
        )));
        let before = step.clone();
        join_corners(&mut step);
        assert_eq!(step, before);
    }
}
