//! Differential harness «Шпангоут»: ядро против аналитических эталонов.
//!
//! Философия проекта: физике верим только там, где есть автосверка с эталоном.
//! Печатает таблицу «численно / эталон / ошибка / допуск» и возвращает код 1,
//! если хотя бы одна проверка вышла за допуск (пригодно для CI).
//!
//! Запуск: `cargo run -p shipyard-harness`

mod deck_front;
mod flex;
mod meeting;
mod ports;
mod reflection;
mod rollover;
mod rivets;
mod wide;

use shipyard_core::flooding::{
    Bulkhead, Compartment, DoorSeal, FloodingNetwork, HullStatus, ImpactEvent, ImpactField,
    ImpactMaterials, ImpactShape, Opening, OpeningKind, Port, Pump,
};
use shipyard_core::geometry::{clip_half_plane, section_properties, HalfPlane, Hull, Point2D};
use shipyard_core::hydrostatics::{
    self, compute, gz, solve_float, solve_heel, solve_sinkage, solve_trim, IntegrationRule,
    MassProperties, SeaSurface, WaterPlane,
};
use shipyard_core::simulation::{Damping, HullResistance, PassingMode, PassingTarget, PassingVessel, ShipWorld, WaveDrag};
use shipyard_core::structure::{thin_wall_uniform, BeamModel, PointLoad};
use shipyard_core::wave::WaveField;
use shipyard_core::{AIR_GAMMA, GRAVITY, P_ATM, RHO_SEAWATER};

const L: f64 = 20.0;
const B: f64 = 6.0;
const D: f64 = 3.0;
const T: f64 = 1.0;
const KG: f64 = 1.5;
const RULE: IntegrationRule = IntegrationRule::Trapezoid;

struct Case {
    group: &'static str,
    name: String,
    unit: &'static str,
    numeric: f64,
    analytic: f64,
    /// Абсолютный допуск.
    tol: f64,
}

impl Case {
    fn ok(&self) -> bool {
        (self.numeric - self.analytic).abs() <= self.tol
    }
    fn err(&self) -> f64 {
        (self.numeric - self.analytic).abs()
    }
}

fn barge() -> Hull {
    Hull::barge("Эталонная баржа", L, B, D, 11)
}

fn mass() -> f64 {
    RHO_SEAWATER * L * B * T
}

fn main() {
    let mut cases: Vec<Case> = Vec::new();
    let mut add = |group: &'static str,
                   name: &str,
                   unit: &'static str,
                   numeric: f64,
                   analytic: f64,
                   tol: f64| {
        cases.push(Case {
            group,
            name: name.to_string(),
            unit,
            numeric,
            analytic,
            tol,
        });
    };
    deck_front::check(&mut add);
    reflection::check(&mut add);
    meeting::check(&mut add);
    wide::check(&mut add);
    ports::check(&mut add);
    rollover::check(&mut add);
    flex::check(&mut add);
    flex::check_build(&mut add);
    flex::check_braces(&mut add);
    rivets::check(&mut add);
    if std::env::args().any(|a| a == "--deck-front") {
        return report(&cases);
    }

    {
        use shipyard_core::geometry::DeckHatch;
        let h = Hull::from_json(include_str!("../../../../shipyard-godot/blueprints/ladoga.json")).unwrap();
        let mut d = h.decks[0].clone();
        d.follow_hull = false;
        d.width = 8.;
        d.x = [-6., 6.];
        // Два выреза по 3 м² и люк с крышкой. Крышка сохраняет массу листа.
        d.hatch = Some(DeckHatch {x:[-2.,1.], y:[-0.5,0.5]});
        let before = d.load();
        for y in [-2., 2.] {
            d.shafts.push(DeckHatch {x:[-2.,1.], y:[y-0.5,y+0.5]});
        }
        let after = d.load();
        let removed = 6.*0.009*7850.;
        add("Верфь", "Масса листа в двух открытых шахтах", "кг", before.0-after.0, removed, 1e-8);
        add("Верфь", "Первый момент вырезов по длине", "кг·м", after.1[0]-before.1[0], 0.5*removed, 1e-8);
    }

    {
        use shipyard_core::geometry::{longitudinal::Mode, LongRun, Stock};
        let mut h = Hull::from_json(include_str!(
            "../../../../shipyard-godot/blueprints/ladoga.json"
        )).unwrap();
        h.workbench = None;
        h.bindings.clear();
        let mid = h.frames[8].section.clone();
        for f in &mut h.frames[5..12] {
            f.section.clone_from(&mid);
        }
        let run = LongRun {
            mode: Mode::Bent, first: 32, last: 40, deck: 0, offset_cm: 0, level_cm: 220,
            pair: true, right: true, width_cm: 16, height_cm: 24, gauge_mm: 6,
            material: Stock::Steel, every: 0, floor: 0, post_cm: 12,
        };
        let (_, q) = h.with_long_run(run).unwrap();
        let kg_m = (2.*0.160*0.006 + 0.228*0.006)*7850.;
        add("Верфь", "Два стрингера на цилиндрической вставке", "кг", q.mass, 12.*kg_m, 1e-8);
        let side = |i: usize| q.paths[&q.placed[i].id].mass;
        add("Верфь", "Разница масс на параллельных бортах", "кг", side(0)-side(1), 0., 1e-8);

        // Два одинаковых плеча от миделя до X = ±3 м. На каждом борт
        // смещается на 60 см. Высоты обоих концов профиля постоянны.
        for f in &mut h.frames[5..12] {
            for p in &mut f.section {
                if p.x != 0. { p.x -= p.x.signum()*0.2*f.station.abs(); }
            }
        }
        let (_, bent) = h.with_long_run(run).unwrap();
        let beam = &bent.paths[&bent.placed[0].id];
        let length = 2.*(9.0_f64+0.36).sqrt();
        add("Верфь", "Стрингер с переломом у миделя", "кг", beam.mass, length*kg_m, 1e-8);
        add("Верфь", "Смещение центра стрингера к оси", "м",
            q.paths[&q.placed[0].id].center[1]-beam.center[1], 0.30, 1e-9);
    }

    {
        use shipyard_core::geometry::{Binding, Line, LinesEdit};
        let mut h = Hull::from_json(include_str!("../../../../shipyard-godot/blueprints/ladoga.json")).unwrap();
        h.bindings.push(Binding::Arch { id: 17, deck: 1, knee_cm: 50 });
        h.refit_bound().unwrap();
        let beam = &h.deck_beams().unwrap()[&17];
        // Двутавр 150 × 240 × 6, пролёт 7,08 м и две прямоугольные кницы.
        let volume = (2.*0.150*0.006 + 0.228*0.006)*7.08 + 0.5*0.5*0.006;
        add("Верфь", "Бимс и две кницы", "кг", beam.mass, volume*7850., 1e-8);
        h.bindings.push(Binding::Foot { id: 20, deck: 1 });
        let raised = h.with_lines(LinesEdit {
            line: Line::Sheer, range: [0,16],
            handles: [[0.,0.2],[0.33,0.2],[0.66,0.2],[1.,0.2]],
        }).unwrap();
        let post = raised.workbench.as_ref().unwrap().blocks.iter().find(|p|p.id==20).unwrap();
        add("Верфь", "Высота пиллерса под крышей", "м", post.dimensions()[2], 7.-4.8, 1e-9);
    }

    {
        use shipyard_core::geometry::{Line, LinesEdit};
        let h = Hull::from_json(include_str!("../../../../shipyard-godot/blueprints/ladoga.json")).unwrap();
        // В середине кривая с двумя ручками +20% даёт 3/4 от 20%.
        let widened = h.with_lines(LinesEdit {
            line: Line::Breadth, range: [0,16],
            handles: [[0.,0.],[0.2,20.],[0.8,20.],[1.,0.]],
        }).unwrap();
        add("Верфь", "Безье, ширина на миделе", "м", widened.breadth(), 8.4*1.15, 1e-9);
    }

    {
        // Прямоугольник 2 × 5 без двух нижних треугольников по 0,5 м².
        // Все образующие сходятся к одной вершине на расстоянии 3 м.
        use shipyard_core::geometry::{loft, Frame};
        let mut section = vec![Point2D::new(0., 0.)];
        section.extend((1..=5).map(|i| Point2D::new(1., i as f64)));
        section.extend((1..=5).rev().map(|i| Point2D::new(-1., i as f64)));
        let mut h = Hull::new("Клин", vec![
            Frame::new(0., section),
            Frame::new(3., vec![Point2D::new(0., 5.); 11]),
        ]);
        h.lofted_shell = Some(true);
        add("Верфь", "Острый нос, объём пирамиды", "м³",
            loft(&h, 11).unwrap().signed_volume(), 9. * 3. / 3., 1e-10);
    }

    {
        use shipyard_core::geometry::{Part, Stock, Tool};
        let mut h = Hull::barge("Стапель", 10., 4., 3., 3);
        h.lofted_shell = Some(false);
        h.fit_walls = true;
        h.rib_runs = vec![[-5., 0., 1.], [0., 5., 0.5]];
        let ribs = 16. * 14. * 0.04 * 0.04 * 7850.;
        add("Верфь", "16 рам по 14 м", "кг", h.equipment_load().0, ribs, 1e-8);
        h.parts.push(Part {
            seam_rows: 0,
            gauge_mm: None,
            kind: Tool::Wall,
            a: [0., -5., 0.],
            b: [0., 5., 5.],
            material: Stock::Steel,
        });
        let (m, moments) = h.equipment_load();
        add("Верфь", "Переборка 4 × 3 м", "кг", m - ribs, 4. * 3. * 0.004 * 7850., 1e-8);
        add("Верфь", "Высота ЦТ", "м", moments[2] / m, 1.5, 1e-10);
    }

    // Из напора 0,5 м: Q = 0,7 A sqrt(2gh), дальность до сухого пола
    // при падении на 1 м = 2 Cd sqrt(h·1). Не используем функции решателя в эталоне.
    let mut tank = FloodingNetwork::new(1.5);
    tank.spatial = true;
    tank.add_compartment(Compartment::new("Трюм", 10., 6., 0., 3.));
    let k = tank.side_breach(0, 0.1, 1., 0., true).unwrap();
    tank.step(1./120.);
    let j = tank.jet(&tank.openings[k]).unwrap();
    add("Вода", "Бортовая пробоина", "м³/с", tank.balance.received*120.,
        0.07*GRAVITY.sqrt(), 1e-10);
    add("Вода", "Падение струи", "м", j.landing().y-j.lip.y,
        0.7*(2.*(1.-tank.total_water()/60.)).sqrt(), 2e-6);

    // Torsvik и др. (2015), таблица 1, Aegna. Справочное сравнение,
    // экспериментальные частоты не подставляются в модель.
    for (name,u,abc) in [("Star",14.2,[0.106,0.149,0.165]),("Superstar",14.2,[0.111,0.151,0.167]),
            ("Viking XPRS",12.8,[0.167,0.196,0.])] {
        let k=1.5*GRAVITY/(u*u);
        let hz=shipyard_core::wave::local::dispersion(k,200.)/std::f64::consts::TAU;
        println!("След {name} при {u} м/с, частота мыса {hz:.4} Гц, A/B/C по данным {abc:?} (0 — нет оценки)");
    }
    // Линейная теория волн Эри, длина 40 м, глубина 8 м.
    add("Вода", "Частота на конечной глубине", "рад/с",
        shipyard_core::wave::local::dispersion(std::f64::consts::TAU / 40., 8.),
        1.1443636435891398, 1e-10);
    {
        use shipyard_core::hydrostatics::Vec3;
        let mut w = ShipWorld::at_equilibrium(
            barge(), MassProperties::new(mass(), KG), RHO_SEAWATER, 1. / 120., RULE,
        ).expect("равновесие баржи");
        assert!(w.set_free_quay(&[[100.,-10.],[100.,10.]]));
        assert!(w.set_cape_berth([0.,-4.]));
        assert!(w.set_cape_mooring(1,true));
        let dock = w.cape_moorings.as_ref().expect("мысовой причал");
        let o = w.origin_world();
        add("Мысовые швартовы", "Свободный трос после подачи", "Н",
            dock.load(&w.body,o).0.norm(),0.,1e-12);
        // Кормовой кнехт x=-13 1/3; клюз симметричной баржи x=-8.
        // У исходного корпуса клюз над ватерлинией на 2 м.
        let dx = 40./3. - 8.;
        let dy = 4. + 1.8 - 3.;
        let dz = 4.36 - 2.;
        let length = |x: f64| (x*x+dy*dy+dz*dz).sqrt();
        let displacement = 0.28;
        w.body.position += Vec3::x()*displacement;
        let pull = 1.8*mass()*(length(dx+displacement)-length(dx)-0.13);
        add("Мысовые швартовы", "Реакция кормового троса при сдвиге", "Н",
            -dock.load(&w.body,w.origin_world()).0.x,
            pull*(dx+displacement)/length(dx+displacement),1e-7);
    }

    {
        use shipyard_core::hydrostatics::Vec3;
        use shipyard_core::simulation::{DepthChart, Strait, StraitSpec};
        let bank=DepthChart { center:[0.,0.],half:[430.,132.],apron:[72.,51.],
            channel:[-32.,30.,35.],depths:[44.,4.65,8.5] };
        let s=Strait::new(StraitSpec{
            bank, berths:[[1200.,-200.],[-1200.,-200.]],
            shores:vec![vec![[-120.,-120.],[120.,-120.],[120.,120.],[-120.,120.]],
                vec![[-1360.,-200.],[-1040.,-200.],[-1040.,-400.],[-1360.,-400.]]],
        },&barge()).expect("пролив");
        let u=Vec3::new(0.,-10.,0.);
        // На оси тени в 270 м по ветру оба множителя продольной
        // огибающей равны единице. Убирается ровно 64% скорости ветра.
        add("Пролив", "Ветер за островом", "м/с",
            s.sheltered_wind(Vec3::new(0.,-270.,0.),u).norm(),3.6,1e-12);
        add("Пролив", "С наветренной стороны тени нет", "м/с",
            s.sheltered_wind(Vec3::new(0.,270.,0.),u).norm(),10.0,1e-12);
        add("Пролив", "Дно на оси прохода", "м",bank.depth(0.,-32.),8.5,1e-12);
    }

    {
        use shipyard_core::simulation::TrafficWake;
        let route = TrafficWake { start: [88.,62.], direction: [-1.,0.], length: 610., speed: 5.8 };
        let arrive = 88. / 5.8 + 62. / 3.;
        add("Кильватер", "До прихода волнового пакета", "м",
            route.height(0., 0., arrive - 8.), 0., 1e-12);
        add("Кильватер", "Гребень на 62 м от линии прохода", "м",
            route.height(0., 0., arrive), 0.53 * (12. / 74.0_f64).sqrt(), 1e-12);
    }

    {
        use shipyard_core::hydrostatics::Vec3;
        use shipyard_core::simulation::CurrentChart;
        let mut w = ShipWorld::at_equilibrium(
            barge(), MassProperties::new(mass(), KG), RHO_SEAWATER, 1. / 120., RULE,
        ).expect("равновесие баржи");
        w.enable_hull_resistance().expect("сопротивление");
        let flow = CurrentChart { center: [0., 0.], reach: [250., 100.], peak: [0., 0.5] };
        assert!(w.set_coastal_current(flow));
        // На половине ширины остаётся 9/16 скорости; в центре сила
        // для неподвижной баржи: 0.5 * 1025 * 1.0 * (20 * 1) * 0.5².
        add("Мысовой поток", "Скорость струи на половине ширины", "м/с",
            w.current_at(Vec3::new(0., 50., 0.)).y, 0.28125, 1e-12);
        add("Мысовой поток", "Сила струи поперёк стоящей баржи", "Н",
            w.hull_resistance_force(w.last_hydro.volume).y, 2562.5, 1e-8);
        w.body.velocity.y = 0.5;
        add("Мысовой поток", "Унос со скоростью воды без боковой силы", "Н",
            w.hull_resistance_force(w.last_hydro.volume).y, 0., 1e-12);
    }

    {
        let w = ShipWorld::at_equilibrium(
            barge(), MassProperties::new(mass(), KG), RHO_SEAWATER, 1. / 120., RULE,
        ).expect("равновесие баржи");
        let land = shipyard_core::simulation::CoastalLand::new_atlas(&w.hull,&[vec![
            [10.,-50.],[100.,-50.],[100.,50.],[10.,50.],
            [10.,15.],[45.,15.],[45.,-15.],[10.,-15.]
        ]]).expect("бухта");
        let o=w.origin_world();
        add("Бухта", "Вода внутри вогнутого контура", "Н",
            land.contact(&w.body,o+hydrostatics::Vec3::x()*20.).force.norm(),0.,1e-12);
        // Нос на x=44,75 м. До дальней стенки остаётся 25 см.
        add("Бухта", "Сжатие кранца у дальнего берега", "Н",
            -land.contact(&w.body,o+hydrostatics::Vec3::x()*34.75).force.x,184_500.,1e-6);
    }

    {
        let w = ShipWorld::at_equilibrium(
            barge(), MassProperties::new(mass(), KG), RHO_SEAWATER, 1. / 120., RULE,
        ).expect("равновесие баржи");
        let land = shipyard_core::simulation::CoastalLand::new(
            &w.hull, &[vec![[10.25,-8.],[20.25,-8.],[20.25,8.],[10.25,8.]]],
        ).expect("район");
        // До западной грани 25 см от носа; восточная грань действует в другую сторону.
        let origin=w.origin_world();
        add("Берег", "Сжатие на 20 см у западной грани", "Н",
            -land.contact(&w.body,origin).force.x,184_500.,1e-6);
        add("Берег", "Сжатие на 20 см у восточной грани", "Н",
            land.contact(&w.body,origin+hydrostatics::Vec3::x()*30.50).force.x,184_500.,1e-6);
    }

    {
        use shipyard_core::hydrostatics::Vec3;
        let mut w = ShipWorld::at_equilibrium(
            barge(), MassProperties::new(mass(), KG), RHO_SEAWATER, 1. / 120., RULE,
        ).expect("равновесие баржи");
        // До стенки 25 см от носа: сжато 20 см; сближение 0,4 м/с.
        assert!(w.set_free_quay(&[[10.25,-5.],[10.25,5.]]));
        w.body.velocity.x = 0.4;
        let q = w.free_quay.as_ref().expect("кранцы");
        let o = w.origin_world();
        add("Причал", "Упругость и демпфер при сближении", "Н",
            -q.contact(&w.body,o).force.x, 371_460., 1e-6);
        w.body.velocity.x = -0.4;
        add("Причал", "Демпфер не тянет корпус за уходящим бортом", "Н",
            -q.contact(&w.body,o).force.x, 184_500., 1e-6);
        add("Причал", "За торцом нет невидимой стенки", "Н",
            q.contact(&w.body,o+Vec3::y()*12.).force.norm(), 0., 1e-12);
    }

    {
        use shipyard_core::hydrostatics::Vec3;
        let mut w = ShipWorld::at_equilibrium(
            barge(), MassProperties::new(mass(), KG), RHO_SEAWATER, 1. / 120., RULE,
        ).expect("равновесие баржи");
        w.enable_hull_resistance().expect("сопротивление");
        w.enable_port_trial();
        let p = w.port_trial.as_ref().expect("порт");
        let y = p.quay_y;
        w.body.position.y = y-12.;
        assert!(w.set_port_current(0., 0.5));
        add("Течение", "Поперечная сила воды для стоящей баржи", "Н",
            w.hull_resistance_force(w.last_hydro.volume).y, 2562.5, 1e-8);
        w.body.velocity.y = 0.5;
        add("Течение", "Унос вместе с водой без поперечной силы", "Н",
            w.hull_resistance_force(w.last_hydro.volume).y, 0., 1e-12);
        let p = w.port_trial.as_ref().expect("порт");
        // На половине полосы у стенки (0.65×ширина) множитель 1/2.
        add("Течение", "Нормальное течение стихает у стенки", "м/с",
            p.current_at(Vec3::new(p.berth_x,y-0.65*B*0.5,0.)).y, 0.25, 1e-12);
    }

    {
        let mut w = ShipWorld::at_equilibrium(
            barge(), MassProperties::new(mass(), KG), RHO_SEAWATER, 1. / 120., RULE,
        ).expect("равновесие баржи");
        w.enable_port_trial();
        assert!(w.set_port_mooring(0, true));
        let p = w.port_trial.as_ref().expect("порт");
        let before = p.mooring_samples(&w.body, w.origin_world(), w.water_level)[0];
        let axis = (before.bollard - before.fairlead).normalize();
        let static_tension = before.tension;
        add("Швартов", "Слабина при креплении", "Н", static_tension, 0., 1e-12);
        // Увели точку крепления на 18 см вдоль троса. После
        // заданных 6 см слабины остаётся 12 см растяжения.
        w.body.position -= axis * 0.18;
        let rate_zero_force = p.mooring_load(&w.body, w.origin_world(), w.water_level).0;
        add("Швартов", "Растяжение 12 см при нулевой скорости", "Н",
            rate_zero_force.dot(&axis), 26_568., 1e-7);
        w.body.velocity = axis * 0.03; // к тумбе, трос укорачивается
        let (force, torque) = p.mooring_load(&w.body, w.origin_world(), w.water_level);
        add("Швартов", "Демпфер при сближении 3 см/с", "Н", force.dot(&axis), 20_479.5, 1e-7);
        let lever = before.fairlead - (w.body.position + axis * 0.18);
        let predicted = (lever.x*axis.y - lever.y*axis.x)*20_479.5;
        add("Швартов", "Момент натянутого троса на носу", "Н·м", torque.z, predicted, 1e-6);
        w.body.velocity = axis;
        add("Швартов", "Не толкает при быстром сближении", "Н",
            p.mooring_load(&w.body, w.origin_world(), w.water_level).0.norm(), 0., 1e-12);
    }

    {
        use shipyard_core::hydrostatics::Vec3;
        let mut hull = Hull::from_json(include_str!(
            "../../../../shipyard-godot/tests/fixtures/deck_scupper.json"
        )).expect("чертёж фальшборта");
        hull.deck_scuppers = true;
        let mut n = FloodingNetwork::from_design(&hull, 0.).expect("сеть настила");
        let o = n.openings.iter().find(|o| o.kind == OpeningKind::Scupper)
            .expect("бортовой шпигат").clone();
        let Port::Compartment(i) = o.a else { panic!("ячейка настила"); };
        n.compartments[i].water = 0.08 * n.compartments[i].plan_area();
        // Свободный сток из слоя толщиной 8 см: интеграл sqrt(h-z)
        // от пола до поверхности, независимо от высоты пустой части створки.
        let width = 0.24_f64.min(0.5*n.compartments[i].length);
        let q = 0.7 * width * (2.*GRAVITY).sqrt() * (2./3.) * 0.08_f64.powf(1.5);
        add("Шпигат", "Сток с палубы при слое 8 см", "м³/с", n.opening_flow(&o), q, 1e-10);
        n.sample_sea(Vec3::z(), |_| 3.6);
        let flooded = n.openings.iter().find(|o| o.kind == OpeningKind::Scupper).unwrap();
        add("Шпигат", "Залитая снаружи створка не пускает море", "м³/с",
            n.opening_flow(flooded), 0., 1e-12);
    }

    {
        use shipyard_core::geometry::DeckHatch;
        let mut h = Hull::from_json(include_str!(
            "../../../../shipyard-godot/blueprints/deck_demo.json"
        )).expect("чертёж наклонной палубы");
        h.decks[0].hatch = Some(DeckHatch { x: [-0.5, 0.6], y: [-0.45, 0.5] });
        let mut n = FloodingNetwork::from_design(&h, 0.1).expect("сеть профильного настила");
        let mut rate = 0.;
        let mut plan = 0.;
        for k in 0..n.openings.len() {
            if n.openings[k].profile_hatch != Some(0) { continue; }
            let Port::Compartment(a) = n.openings[k].a else { panic!("верхняя ячейка"); };
            let c = &mut n.compartments[a];
            c.water = c.plan_area() * 0.08;
            n.openings[k].open = true;
            rate += n.opening_flow(&n.openings[k]);
            plan += n.openings[k].area;
        }
        // Независимая площадь выреза: 1.10 × 0.95. Во всех верхних
        // ячейках слой 8 см и один и тот же напор над местной кромкой.
        add("Люк в профиле", "Сумма площадей участков выреза", "м²",plan,1.045,1e-10);
        add("Люк в профиле", "Суммарный расход при напоре 8 см", "м³/с",rate,
            0.7 * 1.045 * (2. * GRAVITY * 0.08).sqrt(),1e-10);
    }

    {
        let design = Hull::from_json(include_str!(
            "../../../../shipyard-godot/tests/fixtures/weather_deck.json"
        )).expect("чертёж палубы");
        let mut net = FloodingNetwork::from_design(&design, 0.1).expect("сеть настила");
        let index = net.openings.iter().position(|o| o.kind == OpeningKind::Hatch)
            .expect("носовой люк");
        let Port::Compartment(deck) = net.openings[index].a else {
            panic!("верхний порт — ячейка настила");
        };
        let hatch = &net.openings[index];
        // 22.5 см воды над отверстием, оба объёма при атмосферном давлении.
        // 1.08 м²=0.60×1.80; до открытия расход нулевой.
        assert!((hatch.area - 1.08).abs()<1e-10);
        let area = net.compartments[deck].plan_area();
        net.compartments[deck].water = 0.225 * area;
        add("Заливание", "Закрытый палубный люк", "м³/с",
            net.opening_flow(&net.openings[index]), 0., 1e-10);
        net.openings[index].open = true;
        add("Заливание", "Открытый люк под 22.5 см воды", "м³/с",
            net.opening_flow(&net.openings[index]), 0.7 * 1.08 * (2. * GRAVITY * 0.225).sqrt(), 1e-10);
    }

    {
        use shipyard_core::hydrostatics::Vec3;
        use shipyard_core::simulation::{PortTrial, RigidBody6};
        let h = barge();
        let mut b = RigidBody6::new(120_000.,Vec3::repeat(100_000.));
        let p = PortTrial::new(&h,&b,Vec3::zeros());
        // От стенки оставлено 0.20 м: 0.25 м сжатия, сближение 0.10 м/с.
        b.position.y=p.quay_y-3.0-0.20;
        b.velocity.y=0.10;
        let (f, yaw)=p.contact(&b,b.position);
        add("Порт", "Сжатие кранца при сближении", "Н",f.y,-270_600.,1e-7);
        add("Порт", "Момент параллельного касания", "Н·м",yaw,0.,1e-7);
    }

    {
        use shipyard_core::hydrostatics::Vec3;
        use shipyard_core::simulation::{InstalledDrive,Propeller};
        let propeller = Propeller {
            center: Vec3::new(-8.,2.,1.), diameter: 2., max_thrust: 15_744.,
            max_rps: 2., rps: 2.,
        };
        let drive = InstalledDrive { id: 2, shaft_id:Some(1), channel:1, axis:Vec3::x(),
            propeller, pitch_ratio:1.0,blades:4,left_hand:false,angle:0. };
        // Равномерный разгон с 0 до 1 об/с за секунду, затем выбег до 0 за 0,625 с.
        let mut rotor = drive;
        rotor.propeller.rps = 0.;
        rotor.propeller.max_rps = 4.;
        for _ in 0..120 { rotor.advance(1., 1./120.); }
        add("Движители", "Фаза при разгоне", "рад", rotor.angle, std::f64::consts::PI, 1e-10);
        for _ in 0..75 { rotor.advance(0., 1./120.); }
        add("Движители", "Фаза после торможения", "рад", rotor.angle, 1.625*std::f64::consts::PI, 1e-10);
        rotor.left_hand = true;
        for _ in 0..60 { rotor.advance(1., 1./120.); }
        add("Движители", "Винт левого вращения", "рад", rotor.angle, 1.375*std::f64::consts::PI, 1e-10);
        let plane=WaterPlane::upright(3.);
        let load = drive.sample(0.,1025.,&plane);
        // Симметричное перо D=2, n=2; плечо до ДП ровно 2 м.
        add("Движители", "Момент бортового винта при полном погружении", "Н·м",
            propeller.center.cross(&(drive.axis*load.thrust)).z,-31_488.,1e-8);
        let mut port_drive = drive;
        port_drive.propeller.center.y = -2.;
        port_drive.channel = 0;
        let mut starboard_drive = drive;
        starboard_drive.propeller.rps = -port_drive.propeller.rps;
        starboard_drive.channel = 2;
        let pair_force = |d: InstalledDrive| d.axis*d.sample(0.,1025.,&plane).thrust;
        let fp = pair_force(port_drive);
        let fs = pair_force(starboard_drive);
        add("Телеграф", "Противоположные винты не дают продольной суммы", "Н",
            (fp+fs).x,0.,1e-8);
        // Два плеча по 2 м и по 15744 Н: оба вклада в одну сторону.
        add("Телеграф", "Момент противоположной тяги двух бортов", "Н·м",
            port_drive.propeller.center.cross(&fp).z+starboard_drive.propeller.center.cross(&fs).z,
            62976.,1e-8);
        let disconnected = InstalledDrive { shaft_id:None,..drive };
        add("Движители", "Отсоединённый вал не передаёт тягу", "Н",
            disconnected.sample(0.,1025.,&plane).thrust,0.,1e-12);
    }

    {
        use shipyard_core::hydrostatics::Vec3;
        use shipyard_core::simulation::{AddedInertia, RigidBody6};
        let m = AddedInertia::from_hull(&barge(),&WaterPlane::upright(1.),1025.);
        let expected = 4.0 * std::f64::consts::PI * 1025.0;
        add("Инерция воды", "Прямоугольная призма, боковой ход", "кг", m.sway_kg, expected, 1e-8);
        add("Инерция воды", "Прямоугольная призма, рыскание", "кг·м²",
            m.yaw_center_kg_m2,expected*400.0/12.0,1e-7);
        let coupled = AddedInertia { sway_kg:50., center_x:2., yaw_center_kg_m2:100. };
        let rigid=RigidBody6::new(100.,Vec3::new(60.,80.,200.));
        let (f, t)=coupled.equivalent_wrench(&rigid,0.,Vec3::new(0.,10.,0.),Vec3::zeros());
        // 150 ay + 100 α = 10, 100 ay + 500 α = 0.
        add("Инерция воды", "Связанное боковое ускорение", "м/с²",f.y/100.,1./13.,1e-10);
        add("Инерция воды", "Связанное угловое ускорение", "рад/с²",t.z/200.,-1./65.,1e-10);
    }

    {
        use shipyard_core::hydrostatics::Vec3;
        use shipyard_core::simulation::Propeller;
        let p = Propeller {
            center: Vec3::new(-8.,0.,1.), diameter: 2., max_thrust: 15_744.,
            max_rps: 2., rps: 2.,
        };
        let plane = WaterPlane::upright(3.);
        // 1025 × 2² × 2⁴ × .24. При Va=2 м/с J=.5 и остаётся 70% тяги.
        let zero = p.sample(0.,1025.,&plane);
        add("Винт", "Статическая тяга на месте", "Н",zero.thrust,15_744.,1e-8);
        add("Винт", "Тяга при числе поступи 0.5", "Н",p.sample(2.,1025.,&plane).thrust,11_020.8,1e-8);
        // Площадь диска равна π м². Баланс импульса на месте даёт
        // квадрат прироста скорости дальней струи = 2T/(ρπ).
        add("Винт", "Скорость струи в швартовном режиме", "м/с",
            zero.jet_delta,(30.72 / std::f64::consts::PI).sqrt(),1e-10);
    }

    {
        use shipyard_core::hydrostatics::Vec3;
        use shipyard_core::simulation::{Rudder, Windage};
        use std::f64::consts::PI;
        let wind = Windage::from_hull(&barge(),WaterPlane::upright(1.));
        let (f, m) = wind.load(Vec3::new(0.,10.,0.),Vec3::new(-1.,0.,1.));
        // Прямоугольная баржа: надводный борт 20×2, центр на 1 м
        // выше и на 1 м впереди заданного ЦТ. q=61.25 Па, Cd=1.05.
        add("Парусность", "Сила ветра на прямоугольный борт", "Н", f.y, 2572.5, 1e-8);
        add("Парусность", "Кренящий момент бокового ветра", "Н·м", m.x, -2572.5, 1e-8);
        let r = Rudder { center: Vec3::new(-9.,0.,0.5), span: 1., area: 2., angle: PI / 6. };
        let force = r.force(Vec3::new(2.,0.,0.),1025.,&WaterPlane::upright(1.0));
        // При 30° sin=1/2, нормальный коэффициент 0.790625 и qA=4100 Н.
        add("Руль", "Нормальная сила полного пера на ходу", "Н", force.norm(), 3241.5625, 1e-8);
        add("Руль", "Стоячая вода и нулевой ход", "Н",
            r.force(Vec3::zeros(),1025.,&WaterPlane::upright(1.0)).norm(), 0., 1e-12);
    }

    {
        use shipyard_core::hydrostatics::Vec3;
        use shipyard_core::wave::WaveComponent;
        use std::f64::consts::PI;
        let model = WaveDrag { length: 100., beam: 10., bow_length: 10. };
        let wave = WaveField::new(vec![WaveComponent::from_wavelength(20., PI, 0.5, 0., 0.)]);
        // Для A=0.5 дисперсия 1/8 м²; B/Lb=1, в полном встречном положении.
        add("Встречная волна", "Отражение короткой волны", "Н",
            model.force(&wave, Vec3::x(), 3., 1025.), 1025. * GRAVITY * 10. / 8., 1e-8);
        let target = PassingTarget {
            position: Vec3::zeros(), forward: Vec3::x(), length: 40., beam: 6.,
            draft: 1.4, height: 3.,
        };
        let mut vessel = PassingVessel::new(PassingMode::NearDeep, target, 0);
        vessel.start.x = 0.0;
        vessel.speed = 2.0;
        let slow = vessel.sample(0, 1. / 120., target, 1025.);
        vessel.speed = 4.0;
        let fast = vessel.sample(0, 1. / 120., target, 1025.);
        add("Расхождение", "Квадрат скорости проходящего судна", "×", fast.force.y / slow.force.y, 4., 1e-10);
        vessel.start.y = -vessel.start.y;
        let mirror = vessel.sample(0, 1. / 120., target, 1025.);
        add("Расхождение", "Симметрия бортовых сил", "Н", fast.force.y + mirror.force.y, 0., 1e-8);
    }

    {
        let r = HullResistance::from_hull(&barge(), WaterPlane::upright(1.))
            .expect("подводная часть контрольной баржи");
        // Независимая геометрия прямоугольной призмы: днище 20×6,
        // борта 2×20×1, торцы 2×6×1. Поперёк работает один борт.
        add("Ход", "Смоченная поверхность баржи", "м²", r.wetted_area, 172.0, 1e-8);
        // U=5.95 м/с даёт Re=10⁸, C_F=1/480. Носовая площадь
        // 6 м² и C_D=0.24; поперечная площадь 20 м² и C_D=1.
        let [fx, fy] = r.force(5.95, -2.0, 1025.0);
        add("Ход", "Сопротивление продольному ходу", "Н", fx, -32628.56661458333, 1e-8);
        add("Ход", "Сопротивление поперечному сносу", "Н", fy, 41000.0, 1e-8);
    }

    {
        use shipyard_core::hydrostatics::Vec3;
        let mut w = ShipWorld::at_equilibrium(
            barge(), MassProperties::new(mass(), KG), RHO_SEAWATER, 1. / 120., RULE,
        ).expect("равновесие баржи");
        w.enable_dynamic_resistance().expect("изменяемая смоченная поверхность");
        // Верх воды на 0,5 м выше при том же корпусе. S = 120 + 52 × 1,5.
        w.body.position.z -= 0.5;
        w.body.velocity = Vec3::new(5.95, -2., 0.);
        let r = w.resistance_now().expect("сопротивление при посадке");
        let f = w.hull_resistance_force(w.hydrostatics_now().volume);
        add("Ход", "Погружение до 1,5 м", "м²", r.wetted_area, 198., 1e-6);
        add("Ход", "Напор заглублённого носа", "Н", f.x,
            -512.5 * (198. / 480. + 0.24 * 9.) * 5.95 * 5.95, 1e-4);
        add("Ход", "Снос при осадке 1,5 м", "Н", f.y, 61500., 1e-4);
        // z = 1 + x/20, нос на 1,5 м, корма на 0,5 м. Нормаль днища
        // проецируется в сторону кормы. Площадь каждого торца B × T.
        let angle = 0.05_f64.atan();
        let mut st = solve_float(&w.hull, &w.mass, w.rho, RULE).expect("посадка баржи");
        st.trim = angle;
        st.sinkage = angle.cos();
        let mut w = ShipWorld::from_float_state(barge(), w.mass, w.rho, 1. / 120., RULE, st);
        w.enable_dynamic_resistance().expect("изменяемая смоченная поверхность");
        let r = w.resistance_now().expect("дифферент");
        add("Ход", "Нос при дифференте", "м²", r.ahead_area, 9. * angle.cos().powi(3), 1e-8);
        add("Ход", "Корма при дифференте", "м²", r.astern_area,
            3. * angle.cos().powi(3) + 120. * angle.sin().powi(3), 1e-8);
    }

    {
        use shipyard_core::hydrostatics::Vec3;
        let mut w = ShipWorld::at_equilibrium(
            barge(), MassProperties::new(mass(), KG), RHO_SEAWATER, 1. / 120., RULE,
        ).expect("равновесие баржи");
        w.enable_distributed_resistance().expect("нагрузка обшивки");
        // Снос на правый борт. Давление на один прямоугольный борт
        // приложено на полуметровой глубине, на метр ниже центра тяжести.
        w.body.velocity = Vec3::y() * 2.;
        let (_, f, m) = w.resistance_load(120.).expect("боковая нагрузка");
        add("Обшивка", "Снос вправо", "Н", f.y, -41000., 1e-6);
        add("Обшивка", "Плечо боковой силы", "Н·м", m.x, -41000., 1e-6);
        add("Обшивка", "Симметрия при сносе", "Н·м", m.z, 0., 1e-6);
        // Поступательное движение по курсу. Трение распределено по днищу
        // и стенкам, напор действует лишь на носовую стенку.
        w.body.velocity = Vec3::x() * 5.95;
        let (_, f, m) = w.resistance_load(120.).expect("ход вперёд");
        let q = 0.5 * RHO_SEAWATER * 5.95 * 5.95;
        add("Обшивка", "Сумма продольных сил", "Н", f.x, -32628.56661458333, 1e-6);
        add("Обшивка", "Дифферент от сопротивления", "Н·м", m.y,
            q * ((120. * 1.5 + 52.) / 480. + 0.24 * 6.), 1e-6);
        // Косая буксировка прямоугольника. Интеграл 3s² на [0,1]
        // равен 1, центр этой составляющей на 3/4 длины по потоку.
        // T/L=1/20, u=±3 м/с, v=0,2 м/с. Обычный снос даёт −410 Н.
        let drift = -0.5 * RHO_SEAWATER * 3. * 0.2 * std::f64::consts::TAU;
        for (u, label) in [(3.0_f64, "Передний ход"), (-3., "Задний ход")] {
            w.body.velocity = Vec3::new(u, 0.2, 0.);
            let (_, f, m) = w.resistance_load(120.).expect("ход под углом");
            add("Дрейф", label, "Н", f.y, -410. + drift, 1e-6);
            let expected = -u.signum() * 5. * drift;
            add("Момент", label, "Н·м", m.z, expected, 0.002 * expected.abs());
        }
        // Чистое вращение. На каждой половине работает встречный борт.
        // Интеграл |x|³ по длине равен L⁴/32. Аналогично по ширине
        // для торцов и днища. Re в ЦТ ограничено снизу 10⁵, Cf = 1/120.
        w.body.velocity = Vec3::zeros();
        w.body.angular_velocity.z = 0.1;
        let (_, f, m) = w.resistance_load(120.).expect("вращение баржи");
        let ends = T * B.powi(4) / 32.;
        let skin = L * B.powi(4) / 32. + 2. * L * T * (B / 2.).powi(3) + 2. * ends;
        let yaw = -0.5 * RHO_SEAWATER * 0.01 * (T * L.powi(4) / 32. + 0.24 * ends + skin / 120.);
        add("Обшивка", "Вращение без сноса", "Н", f.norm(), 0., 1.);
        add("Обшивка", "Торможение рыскания", "Н·м", m.z, yaw, 0.002 * yaw.abs());
        // Ограничитель импульса на чрезмерной скорости. За шаг
        // гасится половина скорости при чистом поступательном движении
        // без плеча. Для плеча 1 м учитываем также обратную инерцию крена.
        w.body.velocity = Vec3::y() * 1e6;
        w.body.angular_velocity = Vec3::zeros();
        let (_, f, _) = w.resistance_load(120.).expect("ограничение импульса");
        let inv = 1. / mass() + 12. / (mass() * (B * B + D * D));
        add("Обшивка", "Ограничение бокового импульса", "Н", f.y, -0.5e6 * 120. / inv, 0.1);
    }

    {
        // Прямоугольная ватерлиния. Интегралы по длине для константы и x².
        use shipyard_core::hydrostatics::Vec3;
        use std::f64::consts::{PI, TAU};
        let dt = 1. / 120.;
        let mut w = ShipWorld::at_equilibrium(
            barge(), MassProperties::new(mass(), KG), RHO_SEAWATER, dt, RULE,
        ).unwrap();
        w.enable_seakeeping().unwrap();
        let water = w.seakeeping.unwrap();
        let a = water.at_cg(w.mass.cg());
        let mu = PI * RHO_SEAWATER * L * B * B / 8.;
        add("Качка", "Вертикальная масса", "кг", a[(0, 0)], mu, 1e-6);
        add("Качка", "Инерция крена", "кг·м²", a[(1, 1)], mu * B * B / 48., 1e-6);
        add("Качка", "Инерция дифферента", "кг·м²", a[(2, 2)], mu * L * L / 12., 1e-6);
        let moved = water.at_cg(w.mass.cg() + Vec3::new(2., 1., 0.));
        add("Качка", "Сдвиг ЦТ на 2 м вперёд", "кг·м", moved[(0, 2)], 2. * mu, 1e-6);
        add("Качка", "Связь крена и дифферента", "кг·м²", moved[(1, 2)], -2. * mu, 1e-6);
        add("Качка", "Перенос инерции", "кг·м²", moved[(2, 2)], mu * (L * L / 12. + 4.), 1e-6);
        let k = RHO_SEAWATER * GRAVITY * L * B;
        let t = water.periods();
        add("Качка", "Вертикальный период", "с", t.x, TAU * ((mass() + mu) / k).sqrt(), 1e-6);
        let angular = |span: f64, factor: f64| {
            let inertia = mass() * (span * span + D * D) / 12. + mu * span * span / factor;
            let gm = T * 0.5 + span * span / (12. * T) - KG;
            TAU * (inertia / (mass() * GRAVITY * gm)).sqrt()
        };
        add("Качка", "Бортовой период", "с", t.y, angular(B, 48.), 1e-6);
        add("Качка", "Килевой период", "с", t.z, angular(L, 12.), 1e-6);
        w.body.position.z += 0.05;
        w.step();
        // При подъёме из воды остаётся 95% исходного водоизмещения.
        let m = mass() + 0.95 * mu;
        let loss = 0.95 * 0.44 * (k * m).sqrt();
        add("Качка", "Возврат с высоты 5 см", "м/с²", w.body.velocity.z / dt,
            -0.05 * k / (m + dt * loss), 1e-6);
    }

    {
        use shipyard_core::hydrostatics::Vec3;
        use shipyard_core::simulation::{SlamLoads, SlamMonitor};
        let mut hull = barge();
        let p = Vec3::new(-2.4, 0., 0.);
        add("Вход в волну", "Плоское днище", "доля",
            SlamLoads::contact_fraction(&hull, p, 2.), 1., 1e-10);
        // Симметричный клин с подъёмом днища 1:1, z=0.08 м через 40 мс.
        for f in &mut hull.frames {
            f.section = vec![Point2D::new(0.,0.), Point2D::new(3.,3.), Point2D::new(-3.,3.)];
        }
        add("Вход в волну", "Клин 45°", "доля",
            SlamLoads::contact_fraction(&hull, p, 2.), 0.16 / 1.08, 1e-10);
        add("Вход в волну", "Полностью смоченная полоса", "доля",
            SlamLoads::contact_fraction(&hull, p, 18.), 1., 1e-10);
        let mut stern = SlamMonitor::at_end(&hull, true);
        let mut bow = SlamMonitor::at_end(&hull, false);
        for m in [&mut stern, &mut bow] {
            m.sample(0., 0.02, RHO_SEAWATER, |p| p.z + 0.04);
            m.sample(0.02, 0.02, RHO_SEAWATER, |p| p.z - 0.04);
            // Плоскость воды Z=2.5−0.1X−0.1Y, на корме X=−8.8, Y=−3.
            m.sample(0.04, 0.02, RHO_SEAWATER, |p| p.z - 2.5 + 0.1*(p.x+p.y));
        }
        let hit = stern.latest.expect("удар кормой");
        add("Вход в волну", "Время контакта", "с", hit.time_s, 0.01, 1e-10);
        add("Вход в волну", "Скоростной напор", "кПа", hit.velocity_head_kpa, 8.2, 1e-10);
        add("Вход в волну", "Превышение над кормой", "м", stern.exposure.peak_m, 0.68, 1e-10);
        add("Вход в волну", "Длительность накрытия", "с", stern.exposure.wet_s, 0.02, 1e-10);
        add("Вход в волну", "Сухой нос", "м", bow.exposure.peak_m, 0., 1e-10);
    }

    {
        // Кромка шириной 1 м, глубина с моря 20 см, открытая палуба сухая.
        // Средняя скорость перелива из интеграла Торричелли по высоте.
        let mut n = FloodingNetwork::new(0.2);
        n.spatial = true;
        n.weather_flow = true;
        n.current_feedback = true;
        let dt = 1. / 120.;
        let mut c = Compartment::new("Настил", 1., 1., 0., 2.);
        c.weather_deck = true;
        n.add_compartment(c.clone());
        n.add_compartment(c.at_x(1.));
        let a = Port::Compartment(0);
        let b = Port::Compartment(1);
        let mut edge = Opening::new("Нос", b, Port::Sea, 1., 0.5, OpeningKind::Gunwale);
        edge.span = 1.;
        edge.xy = Some([2., 0.]);
        edge.cd = 0.6;
        n.add_opening(edge);
        let mut link = Opening::new("Настил", a, b, 2., 1., OpeningKind::Passage);
        link.span = 2.;
        link.xy = Some([1., 0.]);
        n.add_opening(link);
        n.step(dt);
        let u = (2. / 3.) * 0.6 * (2. * GRAVITY * 0.2).sqrt();
        let v = u * 0.2 * dt;
        add("Палуба", "Принято от гребня", "м³", n.total_water(), v, 1e-10);
        add("Палуба", "Скорость от носа к корме", "м/с", n.current(1)[0], -u, 1e-10);
        n.openings[0].open = false;
        // На сухой левой стороне поток Русанова из правой части
        // равен −h·(u + √(gh)/2). За кромкой вода больше не поступает.
        n.step(dt);
        let moved = v * (u + 0.5 * (GRAVITY * v).sqrt()) * dt;
        add("Палуба", "Фронт на сухом настиле", "м³", n.compartments[0].water, moved, 1e-10);
        add("Палуба", "Сумма после переноса", "м³", n.total_water(), v, 1e-10);
        let drag = (GRAVITY * v).sqrt() * dt;
        let p = -u * v * (1. - drag) - 0.5 * GRAVITY * v * v * dt;
        let current = n.current(0)[0] * n.compartments[0].water
            + n.current(1)[0] * n.compartments[1].water;
        add("Палуба", "Импульс воды", "кг·м/с", current * n.rho, p * n.rho, 1e-9);
        add("Палуба", "Ответ корпуса", "Н", n.current_load_at(Default::default()).0.x,
            (-u * v - p) * n.rho / dt, 1e-8);
    }

    {
        // Прорыв плотины на сухой горизонтальный настил. В сечении затвора
        // h*=4h/9, u*=2sqrt(gh)/3 по Риттеру. На первом шаге фронт ещё
        // не влияет на соседние границы. Измеряем по фактической прибавке.
        for axis in 0..2 {
            let mut n = FloodingNetwork::new(0.);
            n.spatial = true;
            n.flow_floor = Some(0.);
            for i in 0..2 {
                let mut c = Compartment::new("Настил", 2., 2., 0., 2.);
                if axis == 0 {
                    c.x_start = 2. * i as f64;
                } else {
                    c.y_center = 2. * i as f64;
                }
                if i == 0 {
                    c.water = 1.6;
                }
                n.add_compartment(c);
            }
            let mut o = Opening::new(
                "Затвор",
                Port::Compartment(0),
                Port::Compartment(1),
                4.,
                1.,
                OpeningKind::Passage,
            );
            o.span = 2.;
            o.xy = Some(if axis == 0 { [2., 0.] } else { [1., 1.] });
            n.add_opening(o);
            n.step(1. / 120.);
            let expected = 2. * (4. * 0.4 / 9.) * (2. * (GRAVITY * 0.4).sqrt() / 3.);
            add(
                "Настил",
                if axis == 0 {
                    "Риттер вдоль"
                } else {
                    "Риттер поперёк"
                },
                "м³/с",
                n.compartments[1].water * 120.,
                expected,
                1e-10,
            );
            n.run(1., 1. / 120.);
            add(
                "Настил",
                if axis == 0 {
                    "Баланс вдоль"
                } else {
                    "Баланс поперёк"
                },
                "м³",
                n.total_water(),
                1.6,
                1e-10,
            );
        }
    }

    {
        // Проём 1 м, в его центре коробчатая опора шириной 10 см.
        // По 20 см основания с каждой стороны затвора. Проверяем
        // отдельно вытеснение и живую ширину в формуле Риттера.
        let mut n = FloodingNetwork::new(0.);
        n.spatial = true;
        n.flow_floor = Some(0.);
        n.floor_posts = Some(vec![[1.8, -0.05, 2.2, 0.05]]);
        let h = 0.4;
        let volume = (2. - 0.2 * 0.1) * h;
        n.add_compartment(Compartment::new("До двери", 2., 1., 0., 2.).with_water(volume));
        n.add_compartment(Compartment::new("За дверью", 2., 1., 0., 2.).at_x(2.));
        let mut door = Opening::new("Дверь", Port::Compartment(0), Port::Compartment(1),
            2., 1., OpeningKind::Door).closed();
        door.span = 2.;
        door.xy = Some([2., 0.]);
        n.add_opening(door);
        n.step(1. / 120.);
        let top = n.water_triangles();
        let mut area = 0.;
        let mut integral = 0.;
        for t in top.chunks_exact(3).filter(|t| t[0].uv[1] == 1.25) {
            let [p, q, r] = [0, 1, 2].map(|i| t[i].position);
            let da = 0.5 * (q - p).cross(&(r - p)).z;
            area += da;
            integral += da * (p.z + q.z + r.z) / 3.;
        }
        add("Пиллерс", "Площадь зеркала до открытия", "м²", area, 1.98, 1e-10);
        add("Пиллерс", "Интеграл над свободным полом", "м³", integral, volume, 1e-10);
        n.openings[0].open = true;
        // Полоса в 10 см даёт ограничение CFL около 7 мс. Берём
        // один шаг в 4,17 мс, пока приёмник у затвора ещё сухой.
        let dt = 1. / 240.;
        n.step(dt);
        let flow = 0.9 * (4. * h / 9.) * (2. * (GRAVITY * h).sqrt() / 3.);
        add("Пиллерс", "Расход через два прохода по 45 см", "м³/с",
            n.compartments[1].water / dt, flow, 1e-10);
    }

    {
        // Уступ 18 см поперёк канала шириной метр. Приёмник ниже кромки
        // не влияет на начальный расход. Выше кромки возможен подпор.
        let basin = |upper: f64, lower: f64| {
            let mut n = FloodingNetwork::new(0.);
            n.spatial = true;
            n.flow_floor = Some(0.);
            n.flow_levels.push(shipyard_core::flooding::FlowLevel { z: 0.18, posts: vec![] });
            n.add_compartment(Compartment::new("Верх", 2., 1., 0.18, 2.).at_x(0.).with_water(2. * upper));
            n.add_compartment(Compartment::new("Низ", 2., 1., 0., 2.18).at_x(2.).with_water(2. * lower));
            let mut o = Opening::new("Уступ", Port::Compartment(0), Port::Compartment(1),
                2., 1.18, OpeningKind::Passage);
            o.span = 2.;
            o.xy = Some([2., 0.]);
            n.add_opening(o);
            n
        };
        let dt = 1. / 240.;
        let mut n = basin(0.30, 0.);
        n.step(dt);
        let q = (4. * 0.30 / 9.) * (2. * (GRAVITY * 0.30).sqrt() / 3.);
        add("Трап", "Начальный расход с кромки", "м³/с", n.compartments[1].water / dt, q, 1e-10);
        n.run(1., dt);
        add("Трап", "Баланс на двух уровнях", "м³", n.total_water(), 0.6, 1e-10);
        let mut n = basin(0., 0.17);
        n.run(1., dt);
        add("Трап", "Подпор на 1 см ниже кромки", "м³", n.compartments[0].water, 0., 1e-12);
        let mut n = basin(0.20, 0.38);
        n.run(1., dt);
        add("Трап", "Общее зеркало над уступом", "м³", n.compartments[0].water, 0.4, 1e-10);

        // За один тик затвор пропускает порцию q·dt. Дальше свободное
        // падение с высоты уступа, остановка без отскока на сухом полу.
        let mut n = basin(0.30, 0.);
        n.falling_streams = true;
        n.current_feedback = true;
        n.floor_posts = Some(vec![]);
        n.openings[0].kind = OpeningKind::Door;
        for c in &mut n.compartments {
            c.y_center = 1.5;
        }
        n.openings[0].xy = Some([2., 1.5]);
        n.step(dt);
        n.openings[0].open = false;
        let mass = n.rho * q * dt;
        let flight = (2. * 0.18 / GRAVITY).sqrt();
        let mut net_impulse = n.current_load_at(Default::default()).0.z * dt;
        add("Падение", "Разгрузка при отрыве", "Н", net_impulse / dt, mass * GRAVITY, 1e-10);
        add("Падение", "В воздухе до удара", "м³", n.airborne_volume(), q * dt, 1e-12);
        let mut tick = 1;
        while n.compartments[1].water == 0. && tick < 120 {
            n.step(dt);
            net_impulse += n.current_load_at(Default::default()).0.z * dt;
            tick += 1;
        }
        let impact = mass * (2. * GRAVITY * 0.18).sqrt();
        add("Падение", "Первый тик касания", "шаг", tick as f64, (flight / dt).ceil(), 0.);
        add("Падение", "Импульс при посадке", "Н·с", n.landing_force() * dt, impact, 1e-10);
        let arm = n.current_load_at(Default::default()).1.x * dt;
        add("Падение", "Момент при посадке за тик", "Н·м·с", arm,
            -1.5 * mass * GRAVITY * dt * (tick - 1) as f64, 1e-10);
        add("Падение", "Поправка за весь полёт", "Н·с", net_impulse, 0., 1e-10);
        add("Падение", "Объём на приёмнике", "м³", n.compartments[1].water, q * dt, 1e-12);
    }

    {
        // Люк открыт один тик. Известны напор над отверстием и высота
        // падения до проступи (не до дна отсека). После закрытия люка
        // выпущенная порция продолжает лететь, затем останавливается.
        use shipyard_core::geometry::{Part, Stock, Tool};
        let mut n = FloodingNetwork::new(0.);
        n.spatial = true;
        n.current_feedback = true;
        n.flow_floor = Some(0.);
        n.floor_posts = Some(vec![]);
        n.falling_streams = true;
        n.ballistic_hatch = true;
        n.profile_steps.push(Part {
            seam_rows: 0,
            gauge_mm: None,
            kind: Tool::Floor,
            material: Stock::Steel,
            a: [0., -0.5, 0.5],
            b: [1., 0.5, 0.5],
        });
        let mut top = Compartment::new("Палуба", 1., 1., 2., 1.)
            .at_x(0.)
            .with_water(0.01);
        top.weather_deck = true;
        n.add_compartment(top);
        n.add_compartment(Compartment::new("Трюм", 1., 1., 0., 2.).at_x(0.));
        let mut hatch = Opening::new(
            "Люк",
            Port::Compartment(0),
            Port::Compartment(1),
            1.,
            2.,
            OpeningKind::Hatch,
        );
        hatch.profile_hatch = Some(0);
        hatch.xy = Some([0.5, 0.]);
        n.add_opening(hatch);
        let dt = 1. / 120.;
        let v = 0.7 * (2. * GRAVITY * 0.01).sqrt() * dt;
        // Пульсации изменяют относительные траектории, но суммарный
        // горизонтальный импульс и момент равны нулю. Через один шаг
        // полёта центр порции опустится на g·dt²/2.
        let mut stream = n.clone();
        stream.stream_breakup = true;
        stream.step(dt);
        stream.openings[0].open = false;
        stream.step(dt);
        let drift = stream.hatch_displacement();
        let load = stream.current_load_at(Default::default());
        add(
            "Струи",
            "Объём выпуска",
            "м³",
            stream.airborne_volume(),
            v,
            1e-12,
        );
        add(
            "Струи",
            "Снос центра без качки",
            "м",
            drift.x.hypot(drift.y),
            0.,
            1e-12,
        );
        add(
            "Струи",
            "Падение центра",
            "м",
            -drift.z,
            GRAVITY * dt * dt / 2.,
            1e-12,
        );
        add(
            "Струи",
            "Боковая реакция",
            "Н",
            load.0.x.hypot(load.0.y),
            0.,
            1e-10,
        );
        add("Струи", "Момент рыскания", "Н·м", load.1.z, 0., 1e-10);
        n.step(dt);
        n.openings[0].open = false;
        add(
            "Люк",
            "Объём в свободном падении",
            "м³",
            n.airborne_volume(),
            v,
            1e-12,
        );
        // Малый наклон после отрыва. За 1/6 с частицы ещё не
        // достигают стен, ускорение в осях сосуда постоянно.
        let mut tilted = n.clone();
        let angle = 2.0_f64.to_radians();
        tilted.up = shipyard_core::hydrostatics::Vec3::new(0., -angle.sin(), angle.cos());
        for _ in 0..20 {
            tilted.step(dt);
        }
        let distance = 0.5 * GRAVITY * (20. * dt).powi(2);
        let offset = tilted.hatch_displacement();
        add("Люк", "Поперечный снос при 2°", "м", offset.y, distance * angle.sin(), 1e-10);
        add("Люк", "Падение при 2°", "м", -offset.z, distance * angle.cos(), 1e-10);
        add("Люк", "Объём при крене", "м³", tilted.total_water(), 0.01, 1e-12);
        let ticks = ((2. * 1.5 / GRAVITY).sqrt() / dt).ceil() as usize;
        for _ in 1..ticks {
            n.step(dt);
        }
        add(
            "Люк",
            "До касания проступи",
            "м³",
            n.compartments[1].water,
            0.,
            1e-12,
        );
        let mut spray = n.clone();
        n.step(dt);
        add(
            "Люк",
            "На проступи после закрытия",
            "м³",
            n.compartments[1].water,
            v,
            1e-12,
        );
        add(
            "Люк",
            "Импульс на проступи",
            "Н·с",
            n.landing_force() * dt,
            n.rho * v * (2. * GRAVITY * 1.5).sqrt(),
            1e-10,
        );
        add("Люк", "Полный объём", "м³", n.total_water(), 0.01, 1e-12);
        // Тот же удар по сухой проступи при √(2g·1,5) > 4,5 м/с.
        // 12% разлетаются, 88% остаются на проступи. Максимум времени
        // вторичного полёта равен 2·0,78·0,45·√(2g·1,5)/g < 0,4 с.
        spray.impact_spray = true;
        spray.step(dt);
        add("Брызги", "В воздухе после удара", "м³", spray.spray_volume(), 0.12 * v, 1e-12);
        add("Брызги", "Остаток на проступи", "м³", spray.compartments[1].water, 0.88 * v, 1e-12);
        for _ in 0..48 { spray.step(dt); }
        add("Брызги", "В воздухе через 0,4 с", "м³", spray.airborne_volume(), 0., 1e-12);
        add("Брызги", "Возврат всего объёма", "м³", spray.compartments[1].water, v, 1e-12);
        add("Брызги", "Полный объём", "м³", spray.total_water(), 0.01, 1e-12);
    }

    {
        // Малое возмущение распадается на две волны. В бассейне длиной
        // 20 м правая половина проходит ct, после отражения — 20−ct.
        let dx = 0.125;
        let mut n = FloodingNetwork::new(0.);
        n.spatial = true;
        n.shallow_water = true;
        for i in 0..160 {
            let x = i as f64 * dx - 10.;
            let h = 1. + 1e-4 * (-0.5 * ((x + 0.5 * dx) / 0.4).powi(2)).exp();
            n.add_compartment(
                Compartment::new("Канал", dx, 1., 0., 2.)
                    .at_x(x)
                    .with_water(h * dx),
            );
            if i > 0 {
                let mut o = Opening::new(
                    "Проход",
                    Port::Compartment(i - 1),
                    Port::Compartment(i),
                    2.,
                    1.,
                    OpeningKind::Passage,
                );
                o.span = 2.;
                o.xy = Some([x, 0.]);
                n.add_opening(o);
            }
        }
        let v = n.total_water();
        for (dt, name, x, tol) in [
            (1.5, "Прямая волна", 1.5 * GRAVITY.sqrt(), 0.012),
            (3., "Отражённая волна", 20. - 4.5 * GRAVITY.sqrt(), 0.04),
        ] {
            n.run(dt, 1. / 120.);
            let mut first = 0.;
            let mut excess = 0.;
            for c in &n.compartments[80..] {
                first += c.center().x * (c.water - dx);
                excess += c.water - dx;
            }
            add("Мелкая вода", name, "м", first / excess, x, tol);
        }
        add(
            "Мелкая вода",
            "Объём после отражения",
            "м³",
            n.total_water(),
            v,
            1e-10,
        );
        // В начальной ступени глубин 1 м и 0,5 м при нулевой скорости
        // сила на единицу плотности и ширины равна g(1²−0,5²)/2.
        for (i, c) in n.compartments.iter_mut().enumerate() {
            c.water = if i < 80 { dx } else { 0.5 * dx };
        }
        let mut fresh = FloodingNetwork::new(0.);
        fresh.spatial = true;
        fresh.shallow_water = true;
        fresh.current_feedback = true;
        fresh.compartments = n.compartments;
        fresh.openings = n.openings;
        fresh.step(1. / 120.);
        // Смещённая точка отчёта на метр выше оси Z=0 и на 2 м правее.
        let point = hydrostatics::Vec3::new(0., 2., 1.);
        let (force, torque) = fresh.current_load_at(point);
        let expected = -0.375 * GRAVITY * fresh.rho;
        add(
            "Реакция воды",
            "Отдача при разгоне",
            "Н",
            force.x,
            expected,
            1e-8,
        );
        add(
            "Реакция воды",
            "Рыскание относительно смещённой точки",
            "Н·м",
            torque.z,
            2. * expected,
            1e-8,
        );
        let p = fresh
            .compartments
            .iter()
            .enumerate()
            .map(|(i, c)| fresh.current(i)[0] * c.water)
            .sum::<f64>();
        add(
            "Мелкая вода",
            "Импульс от перепада",
            "м⁴/с",
            p,
            0.375 * GRAVITY / 120.,
            1e-10,
        );
    }
    {
        // Два прямоугольных бассейна по 2 × 1 м с глубинами 0,8 и 0,2 м.
        // Независимое интегрирование высот треугольников относительно пола.
        let mut n = FloodingNetwork::new(0.);
        n.spatial = true;
        n.add_compartment(
            Compartment::new("Слева", 2., 1., 0., 2.)
                .at_x(-2.)
                .with_water(1.6),
        );
        n.add_compartment(Compartment::new("Справа", 2., 1., 0., 2.).with_water(0.4));
        let mut door = Opening::new(
            "Свободный проход",
            Port::Compartment(0),
            Port::Compartment(1),
            2.,
            1.,
            OpeningKind::Door,
        );
        door.xy = Some([0., 0.]);
        door.span = 2.;
        n.add_opening(door);
        let mut v = [0.; 2];
        for t in n.water_triangles().chunks(3).filter(|t| t[0].uv[1] == 1.) {
            let [a, b, c] = [0, 1, 2].map(|i| t[i].position);
            let side = usize::from(a.x + b.x + c.x > 0.);
            v[side] += (b - a).cross(&(c - a)).z.abs() * (a.z + b.z + c.z) / 6.;
        }
        add("Проём", "Объём до стыка", "м³", v[0], 1.6, 1e-10);
        add("Проём", "Объём за стыком", "м³", v[1], 0.4, 1e-10);
    }
    {
        use shipyard_core::hydrostatics::Vec3;
        let mut n = FloodingNetwork::new(1.);
        n.spatial = true;
        n.add_compartment(Compartment::new("Сечение", 4., 4., 0., 3.).with_water(16.));
        // Глубина от 0,5 до 1,5 м. Две трапеции длиной 4 м каждая.
        n.sample_sea(Vec3::new(0., -0.25, 1.).normalize(), |_| 0.);
        let [left, right] = n.water_by_side();
        add("По бортам", "ЛБ при крене вправо", "м³", left, 6., 1e-10);
        add("По бортам", "ПБ при крене вправо", "м³", right, 10., 1e-10);
        let mut rim = Opening::new(
            "Правая кромка",
            Port::Sea,
            Port::Compartment(0),
            4.,
            3.5,
            OpeningKind::Gunwale,
        );
        rim.span = 1.;
        rim.xy = Some([2., 2.]);
        n.add_opening(rim);
        add(
            "По бортам",
            "кромка ПБ над морем",
            "м",
            n.gunwale_clearance()[1].unwrap_or(f64::NAN),
            10. / 17_f64.sqrt() - 1.,
            1e-10,
        );
        // Кромка справа. При смоченном дне момент добавленного объёма
        // относительно ДП равен объёму, умноженному на плечо 2 м.
        n.inertial = true;
        n.sea_level = 3.1;
        n.sample_sea(Vec3::z(), |_| 0.);
        n.step(1. / 120.);
        let moment = n.total_water() * n.surface(0).centroid.y;
        add(
            "По бортам",
            "первый момент притока",
            "м⁴",
            moment,
            2. * (n.total_water() - 16.),
            1e-9,
        );
    }
    {
        // Ступень крена. Через половину затухающего периода достигается
        // первый экстремум. Эталон по логарифмическому декременту.
        use shipyard_core::hydrostatics::Vec3;
        let mut n = FloodingNetwork::new(0.);
        n.spatial = true;
        n.inertial = true;
        n.add_compartment(Compartment::new("Трюм", 4., 6., 0., 3.).with_water(24.));
        n.step(1. / 120.);
        n.sample_sea(Vec3::new(0., -0.06, 1.).normalize(), |_| 0.);
        let zeta = 0.12_f64;
        let pi = std::f64::consts::PI;
        let period = (4. * pi * 6. / (GRAVITY * (pi / 6.).tanh() * (1. - zeta * zeta))).sqrt();
        let ratio = (-pi * zeta / (1. - zeta * zeta).sqrt()).exp();
        let y = 6. * 6. * 0.06 / 12.;
        n.run(period * 0.5, period / 480.);
        add(
            "Инерция воды",
            "центр Y · первый максимум",
            "м",
            n.surface(0).centroid.y,
            y * (1. + ratio),
            1e-10,
        );
        // Высота центра клина меняется на B²(s²−s₀²)/(24h).
        let slope = 0.06 * (1. + ratio);
        let dz = 36. * (slope.powi(2) - 0.06_f64.powi(2)) / 24.;
        add(
            "Инерция воды",
            "добавочный момент при первом набеге",
            "Н·м",
            n.slosh_roll_nm(),
            24. * RHO_SEAWATER * GRAVITY * (y * ratio + 0.06 * dz) / 1.0036_f64.sqrt(),
            1e-6,
        );
        n.run(period * 0.5, period / 480.);
        add(
            "Инерция воды",
            "центр Y · первый минимум",
            "м",
            n.surface(0).centroid.y,
            y * (1. - ratio.powi(2)),
            1e-10,
        );
        n.run(120., 1. / 120.);
        add(
            "Инерция воды",
            "момент от поперечного смещения в покое",
            "Н·м",
            n.surface(0).centroid.y * n.total_water() * n.rho * GRAVITY * n.up.z,
            y * 24. * RHO_SEAWATER * GRAVITY * n.up.z,
            1e-4,
        );
    }

    {
        use shipyard_core::geometry::{panel_load, Part, Stock, Tool};
        let floor = Part {
            seam_rows: 0,
            gauge_mm: None,
            kind: Tool::Floor,
            a: [0., 0., 1.],
            b: [4., 2., 1.],
            material: Stock::Steel,
        };
        let stairs = Part {
            kind: Tool::Stairs,
            b: [1., 1., 1.],
            ..floor
        };
        let (m, moment) = panel_load(&[floor, stairs]);
        add("план", "стальная палуба с вырезом", "кг", m, 219.8, 1e-10);
        add(
            "план",
            "смещение центра из-за выреза",
            "м",
            moment[1] / m,
            7.5 / 7.,
            1e-10,
        );
    }

    // Два одинаковых затопленных отверстия последовательно, на каждое
    // приходится половина общего перепада уровней (2 м).
    {
        let mut net = FloodingNetwork::new(4.);
        net.spatial = true;
        net.add_compartment(Compartment::new("нижняя", 1., 1., 0., 1.).with_water(1.));
        net.add_compartment(Compartment::new("верхняя", 1., 1., 1., 3.).with_water(1.));
        net.breach(0, 0.1, 0.);
        net.add_opening(Opening::new(
            "шахта",
            Port::Compartment(0),
            Port::Compartment(1),
            0.1,
            1.,
            OpeningKind::Passage,
        ));
        net.step(0.001);
        add(
            "подпор",
            "два отверстия последовательно",
            "м³/с",
            net.openings[0].moved,
            0.07 * (2. * GRAVITY).sqrt(),
            1e-10,
        );
    }

    {
        use shipyard_core::geometry::{Block, Component, Stock, Workbench};
        let b = Block {
            coal_pct: None,
            decor_profile: None,
            drive: None,
            id: 1,
            kind: Component::Block,
            gauge_mm: 6,
            tip: [0; 2],
            door_gap_mm: 0,
            at: [100, 0, 0],
            size: [25, 100, 100],
            axes: [1, 2, 3],
            material: Stock::Steel,
            colors: std::array::from_fn(|_| "838383".into()),
            glow: [false; 6],
            name: String::new(),
            limit: 90.,
            active: false,
        };
        add("верфь", "лист стали 4 мм, 1 м²", "кг", b.mass(), 31.4, 1e-9);
        use shipyard_core::simulation::steam::{pressure, work_kj};
        // За одну постоянную времени остаётся 1/e начальной разницы скоростей.
        add("Дым", "Дрейф при ветре 10 м/с за 0,42 с", "м",
            10. * (0.42 - shipyard_core::simulation::steam::entrainment(0.42)),
            4.2 / std::f64::consts::E, 1e-10);
        // Ø100 мм, 5 м, два колена. K=6+1,5+1,5=9. При H=9 м v=√(2g).
        use shipyard_core::flooding::{bilge_flow,steam_per_m3};
        add("Осушение","Напор после подъёма на 3 м","м³/с",
            bilge_flow(9.,3.,0.1,5.,2), std::f64::consts::PI/400.*(2.*9.80665_f64).sqrt(),1e-10);
        add("Осушение","При 3 барах не поднять на 5 м","м³/с",
            bilge_flow(3.,5.,0.1,5.,2),0.,1e-10);
        add("Осушение","Выхлоп на 1 м³ пресной воды","кг",
            steam_per_m3(1000.),117679.8/66000.,1e-10);
        // Проводимость в м³/(с·√м). Баланс при 2√(10−h)=√h даёт h=8.
        // При критическом истечении массовый поток через единицу площади
        // равен ρ₀ a₀ (5/6)³. Пересчёт в объём при половине атмосферного давления.
        use shipyard_core::flooding::{air_suction, suction_head};
        let sonic = (1.4_f64 * 287. * 293.15).sqrt();
        let choke = 0.62 * 0.00015 * sonic * (5_f64 / 6.).powi(3);
        add("Осушение", "Воздух без разрежения", "м³/с",
            air_suction(0.00015, 0.), 0., 1e-10);
        add("Осушение", "Критический расход при 0,5 атм", "м³/с",
            air_suction(0.00015, 50662.5), 2. * choke, 1e-10);
        add("Осушение", "Ограничение расширения", "м³/с",
            air_suction(0.00015, 101325.), 10. * choke, 1e-10);
        add("Осушение", "Две ветви, одна помпа", "м",
            suction_head(&[(10.,0.01);2], &[(0.,0.01,0.08)]).unwrap_or(f64::NAN), 8., 1e-10);
        add("Осушение", "Две помпы, одна ветвь", "м",
            suction_head(&[(10.,0.01)], &[(0.,0.01,0.08);2]).unwrap_or(f64::NAN), 2., 1e-10);
        add("Осушение", "Лимит 10 л/с и обратный клапан", "м",
            suction_head(&[(10.,0.01),(7.,0.01)], &[(0.,0.01,0.01)]).unwrap_or(f64::NAN), 9., 1e-10);
        // Два одинаковых ввода по 40 кВт при перепаде 1 бар.
        // Половина расхода на каждом даёт четверть перепада.
        use shipyard_core::simulation::steam::{header_balance, Inlet};
        let hot = Inlet { bar: 10., pipe_kw: 40., available_kw: 80. };
        let cold = Inlet { bar: 6., ..hot };
        add("Пар", "Общий коллектор, два ввода", "бар",
            header_balance(&[hot, hot], 40.).0, 9.75, 1e-10);
        add("Пар", "Обратный клапан при 6 бар", "бар",
            header_balance(&[hot, cold], 20.).0, 9.75, 1e-10);
        add("Пар", "Предел испарения и сечения", "кВт",
            header_balance(&[hot, Inlet { available_kw: 5., ..cold }], 100.).1, 45., 1e-10);
        // D=0,1 м, L=8 м, два колена. K=2+2+1,5=5,5.
        add("Пар", "Расход при перепаде 11 кПа", "кг/с",
            shipyard_core::simulation::steam::pipe_capacity(0.1,8.,2,2.5,11000.),
            std::f64::consts::PI/4.,1e-10);
        add("Пар", "Холодная вода", "бар", pressure(20.), 0., 1e-10);
        add("Пар", "Насыщение 180 °C", "бар", pressure(180.), 9.02, 1e-9);
        add("Пар", "Клапан 195 °C", "бар", pressure(195.), 13.04, 1e-9);
        let stage = (0.2_f64/10.03).cbrt();
        let delta = 453.15*(1.-stage.powf(3./13.));
        add("Пар", "Три ступени при 180 °C", "кДж/кг", work_kj(180.), 3.*0.55*2.08*delta, 1e-8);
        // Полезный объём 2 × 1 × 1 м, стенки и дно по 10 мм.
        let mut bin = Block {
            kind: Component::Bunker,
            at: [0, 0, 200],
            size: [202, 102, 101],
            gauge_mm: 10,
            coal_pct: Some(0),
            ..b.clone()
        };
        let shell = bin.mass();
        let empty_moment = bin.load_center()[2] * shell;
        add("Котельная", "Открытый короб", "кг", shell, (2.02*1.02*0.01+2.*(2.02+1.)*0.01)*7850., 1e-8);
        bin.coal_pct = Some(50);
        add("Котельная", "Половина запаса угля", "кг", bin.mass()-shell, 800., 1e-8);
        add("Котельная", "Вертикальный момент угля", "кг·м", bin.mass()*bin.load_center()[2]-empty_moment, 800.*2.26, 1e-8);
        let pipe = Block {
            kind: Component::Uptake, size: [100, 100, 400], gauge_mm: 10, ..b.clone()
        };
        let wall = std::f64::consts::PI*0.99*0.01*4.*7850.;
        add("Котельная", "Тоннель дымохода", "кг", pipe.mass(), wall, 1e-8);
        let beam = Block {
            coal_pct: None,
            decor_profile: None,
            kind: Component::Beam,
            at: [-10, -300, 270],
            size: [20, 600, 30],
            axes: [2, -1, 3],
            gauge_mm: 10,
            ..b.clone()
        };
        let column = Block {
            coal_pct: None,
            decor_profile: None,
            drive: None,
            id: 2,
            kind: Component::Pillar,
            at: [-5, -5, 0],
            size: [10, 10, 270],
            axes: [3, 2, -1],
            gauge_mm: 5,
            ..b.clone()
        };
        let mut crest = FloodingNetwork::new(0.);
        crest.spatial = true;
        let a = crest.add_compartment(Compartment::new("трюм", 2., 2., 0., 3.).with_water(6.004));
        let b_id =
            crest.add_compartment(Compartment::new("гребень", 0.02, 2., 1., 2.).with_water(0.02));
        crest.add_opening(Opening::new(
            "проход",
            Port::Compartment(a),
            Port::Compartment(b_id),
            1.,
            1.,
            OpeningKind::Passage,
        ));
        crest.step(1. / 120.);
        add(
            "перелив",
            "уровень над переборкой",
            "м",
            crest.compartments[b_id].level(),
            6.064 / 4.04,
            1e-10,
        );
        let mut test = Hull::barge("проба набора", 20., 6., 3., 11);
        test.workbench = Some(Workbench {
            spans: vec![],
            bounds: [4000, 2000, 1000],
            step_cm: 25,
            blocks: vec![beam.clone(), column],
            links: vec![],
        });
        // Две полки по 200×10 и стенка 280×10 мм, независимая сумма прямоугольников.
        let i = (2. * (200. * 10_f64.powi(3) / 12. + 2000. * 145_f64.powi(2))
            + 10. * 280_f64.powi(3) / 12.)
            * 1e-12;
        let result = test.check_member(1, 10000.).unwrap();
        add("набор", "масса двутавра", "кг", beam.mass(), 320.28, 1e-8);
        let inertia = beam.profile().unwrap().unwrap().inertia(beam.mass());
        let weak = (2. * 10. * 200_f64.powi(3) + 280. * 10_f64.powi(3)) / 12. * 1e-12;
        add(
            "набор",
            "инерция бимса вокруг Y",
            "кг·м²",
            inertia[1],
            7850. * 6. * (i + weak),
            1e-9,
        );
        add(
            "набор",
            "инерция бимса вокруг X",
            "кг·м²",
            inertia[0],
            320.28 * 3. + 7850. * 6. * i,
            1e-9,
        );
        add(
            "набор",
            "прогиб бимса, пролёт 3 м",
            "мм",
            result.deflection_mm,
            5. * 10000. * 81. * 1000. / (384. * 210e9 * i),
            1e-9,
        );
        add(
            "набор",
            "напряжение в полке",
            "МПа",
            result.stress_mpa,
            11250. * 0.15 / i * 1e-6,
            1e-9,
        );
        // Площадь трубы 1900 мм². На длине 2,7 м ограничивает текучесть.
        add(
            "набор",
            "предел пиллерса",
            "кН",
            test.check_member(2, 0.).unwrap().axial_capacity_kn,
            475.,
            1e-8,
        );
        test.workbench.as_mut().unwrap().blocks[1].size[2] = 600;
        let euler = std::f64::consts::PI.powi(2) * 210000. * (100_f64.powi(4) - 90_f64.powi(4))
            / 12.
            / 6000_f64.powi(2);
        add(
            "набор",
            "устойчивость длинной стойки",
            "кН",
            test.check_member(2, 0.).unwrap().axial_capacity_kn,
            euler / 1000.,
            1e-8,
        );
        let mut hull = Hull::barge("тест", 20., 6., 3., 11);
        hull.workbench = Some(Workbench {
            spans: vec![],
            bounds: [4000, 2000, 1000],
            step_cm: 25,
            blocks: vec![b],
            links: vec![],
        });
        let (_, mp) = hydrostatics::design_float(&hull).unwrap();
        let world = ShipWorld::at_equilibrium(hull, mp, RHO_SEAWATER, 1. / 120., RULE).unwrap();
        let base = 129150.;
        let expected = base * 45. / 12. + 31.4 * 2. / 12. + base * 31.4 / (base + 31.4) * 1.25;
        add(
            "верфь",
            "инерция крена с блоком",
            "кг·м²",
            world.body.inertia_body.x,
            expected,
            1e-7,
        );
    }

    {
        let mut n = FloodingNetwork::new(-1.);
        n.spatial = true;
        n.add_compartment(Compartment::new("каюта", 1., 1., 0., 2.));
        n.add_opening(Opening::new(
            "проём",
            Port::Sea,
            Port::Compartment(0),
            1.,
            2.,
            OpeningKind::Passage,
        ));
        n.smoke_test(0);
        n.step(2.);
        add(
            "воздух",
            "вынос примеси за 2 с",
            "г",
            1000. * n.compartments[0].smoke_kg,
            10. * (-0.15_f64).exp(),
            1e-10,
        );
    }

    // Эталон интеграла Торричелли: 1 м ширины, нижние 0.5 м двери под водой.
    {
        let mut net = FloodingNetwork::new(1.);
        net.spatial = true;
        net.add_compartment(Compartment::new("помещение", 4., 2., 0., 3.));
        let mut door = Opening::new(
            "дверь",
            Port::Sea,
            Port::Compartment(0),
            2.,
            1.5,
            OpeningKind::Door,
        );
        door.span = 2.;
        let expected = 0.7 * (2. * GRAVITY).sqrt() * 2. / 3. * 0.5_f64.powf(1.5);
        add(
            "заливание",
            "частично погружённая дверь",
            "м³/с",
            net.opening_flow(&door),
            expected,
            1e-10,
        );
        // Полотно шириной 1 м; напор 1 м в начале щели. Верх сухой,
        // косяки дают суммарно 6 мм ширины выше порога.
        door.open = false;
        door.z = 1.;
        door.xy = Some([0., 0.]);
        door.door_seal = Some(DoorSeal::new(true, 1, [-0.5, 0.5, 0., 2.]));
        let expected =
            0.7 * (2. * GRAVITY).sqrt() * 2. / 3. * (1. - 0.994 * (1. - 0.012_f64).powf(1.5));
        add(
            "заливание",
            "щели каютной двери",
            "м³/с",
            net.opening_flow(&door),
            expected,
            1e-10,
        );
        net.compartments[0].water = 4.;
        let up = hydrostatics::Vec3::new(0., -1., 1.).normalize();
        let c = Compartment::new("клин", 4., 2., 0., 2.).with_water(8.);
        let wet = c.water_surface(up);
        add(
            "заливание",
            "поперечный центр клина",
            "м",
            wet.centroid.y,
            1. / 3.,
            1e-9,
        );
        add(
            "заливание",
            "высота центра клина",
            "м",
            wet.centroid.z,
            2. / 3.,
            1e-9,
        );
        net.sea_level = 1.8;
        let vent = Opening::new(
            "вентиляция",
            Port::Sea,
            Port::Compartment(0),
            0.1,
            1.6,
            OpeningKind::Vent,
        );
        add(
            "заливание",
            "напор над вентиляцией",
            "м³/с",
            net.opening_flow(&vent),
            0.07 * (2. * GRAVITY * 0.2).sqrt(),
            1e-10,
        );
    }
    // ---------- ГЕОМЕТРИЯ ----------
    let rect = vec![
        Point2D::new(-3.0, 0.0),
        Point2D::new(3.0, 0.0),
        Point2D::new(3.0, 3.0),
        Point2D::new(-3.0, 3.0),
    ];
    let s = section_properties(&rect);
    add(
        "геометрия",
        "площадь прямоугольника 6×3",
        "м²",
        s.area,
        18.0,
        1e-12,
    );
    add(
        "геометрия",
        "I_x прямоугольника = b·h³/12",
        "м⁴",
        s.i_about_x,
        6.0 * 27.0 / 12.0,
        1e-12,
    );
    let tri = vec![
        Point2D::new(0.0, 0.0),
        Point2D::new(4.0, 0.0),
        Point2D::new(0.0, 3.0),
    ];
    let st = section_properties(&tri);
    add(
        "геометрия",
        "площадь треугольника = b·h/2",
        "м²",
        st.area,
        6.0,
        1e-12,
    );
    add(
        "геометрия",
        "I_x треугольника = b·h³/36",
        "м⁴",
        st.i_about_x,
        4.0 * 27.0 / 36.0,
        1e-12,
    );
    let trap = vec![
        Point2D::new(-3.0, 0.0),
        Point2D::new(3.0, 0.0),
        Point2D::new(1.0, 4.0),
        Point2D::new(-1.0, 4.0),
    ];
    add(
        "геометрия",
        "площадь трапеции = (a+b)h/2",
        "м²",
        section_properties(&trap).area,
        (6.0 + 2.0) * 4.0 / 2.0,
        1e-12,
    );
    let heel = 0.2_f64;
    let heeled = section_properties(&clip_half_plane(&rect, &HalfPlane::heeled(heel, 1.0)));
    add(
        "клиппинг",
        "накренённое сечение A = B·d/cos φ",
        "м²",
        heeled.area,
        6.0 / heel.cos(),
        1e-10,
    );
    add(
        "клиппинг",
        "погружённый + надводный = полный",
        "м²",
        section_properties(&clip_half_plane(&rect, &HalfPlane::upright(1.3))).area
            + section_properties(&clip_half_plane(&rect, &HalfPlane::upright(1.3).flipped())).area,
        18.0,
        1e-9,
    );

    // ---------- ГИДРОСТАТИКА ----------
    let hull = barge();
    let m = mass();
    let mp = MassProperties::new(m, KG);
    let h = compute(&hull, &WaterPlane::upright(T), RULE).unwrap();
    add(
        "гидростатика",
        "объём V = L·B·T",
        "м³",
        h.volume,
        L * B * T,
        1e-9,
    );
    add("гидростатика", "ЦВ: KB = T/2", "м", h.kb, T / 2.0, 1e-12);
    add(
        "гидростатика",
        "площадь ватерлинии = L·B",
        "м²",
        h.awp,
        L * B,
        1e-9,
    );
    add(
        "гидростатика",
        "I_T = L·B³/12",
        "м⁴",
        h.i_t,
        L * B.powi(3) / 12.0,
        1e-8,
    );
    add(
        "гидростатика",
        "I_L = B·L³/12",
        "м⁴",
        h.i_l,
        B * L.powi(3) / 12.0,
        1e-7,
    );
    add(
        "гидростатика",
        "BM = B²/(12T)",
        "м",
        h.bm_t,
        B * B / (12.0 * T),
        1e-12,
    );
    let draft = solve_sinkage(&hull, 0.0, 0.0, m, RHO_SEAWATER, RULE).unwrap();
    add(
        "гидростатика",
        "осадка T = m/(ρ·L·B)",
        "м",
        draft,
        m / (RHO_SEAWATER * L * B),
        1e-9,
    );
    let float = solve_float(&hull, &mp, RHO_SEAWATER, RULE).unwrap();
    let gm_an = T / 2.0 + B * B / (12.0 * T) - KG;
    add(
        "остойчивость",
        "GM = KB + BM − KG",
        "м",
        float.gm,
        gm_an,
        1e-9,
    );

    let bm = B * B / (12.0 * T);
    for deg in [10.0_f64, 15.0] {
        let a = deg.to_radians();
        let num = gz(&hull, &mp, RHO_SEAWATER, a, 0.0, RULE).unwrap();
        let exact = a.sin() * (gm_an + 0.5 * bm * a.tan().powi(2));
        add(
            "остойчивость",
            &format!("GZ wall-sided при {deg:.0}°"),
            "м",
            num,
            exact,
            1e-8,
        );
    }

    let (w_cargo, dy) = (10_000.0_f64, 3.0_f64);
    let shifted = mp.shift_cargo_transverse(w_cargo, dy);
    let tcg = w_cargo * dy / m;
    let heel_num = solve_heel(&hull, &shifted, RHO_SEAWATER, 0.0, RULE).unwrap();
    // Эталон: tan φ·(GM + ½BM tan²φ) = TCG (независимая бисекция).
    let f = |x: f64| x * (gm_an + 0.5 * bm * x * x) - tcg;
    let (mut lo, mut hi) = (0.0, 1.0);
    for _ in 0..200 {
        let mid = 0.5 * (lo + hi);
        if f(mid) > 0.0 {
            hi = mid
        } else {
            lo = mid
        }
    }
    add(
        "остойчивость",
        "крен от груза 10 т × 3 м",
        "рад",
        heel_num,
        (0.5 * (lo + hi)).atan(),
        1e-7,
    );

    let (w_l, dx) = (10_000.0_f64, 5.0_f64);
    let shifted_l = mp.shift_cargo_longitudinal(w_l, dx);
    let bm_l = L * L / (12.0 * T);
    let gm_l = T / 2.0 + bm_l - KG;
    let lcg = w_l * dx / m;
    // tan θ·(GM_L + ½·BM_L·tan²θ) = LCG — полный wall-sided эталон.
    let mut tan_t = lcg / gm_l;
    for _ in 0..8 {
        tan_t = lcg / (gm_l + 0.5 * bm_l * tan_t * tan_t);
    }
    // Симпсон: ∫A·x dx квадратичен, трапеции на 11 станциях дают ~2% ошибки LCF.
    let trim_num = solve_trim(
        &hull,
        &shifted_l,
        RHO_SEAWATER,
        0.0,
        IntegrationRule::Simpson,
    )
    .unwrap();
    add(
        "остойчивость",
        "дифферент: tan θ·(GM_L+½BM_L tan²θ)=LCG",
        "рад",
        trim_num,
        tan_t.atan(),
        1e-9,
    );
    let trim_trap = solve_trim(&hull, &shifted_l, RHO_SEAWATER, 0.0, RULE).unwrap();
    add(
        "остойчивость",
        "дифферент на трапециях (11 станций)",
        "рад",
        trim_trap,
        tan_t.atan(),
        5e-4,
    );

    let (tl, tb) = (6.0_f64, 4.0_f64);
    let fs = hydrostatics::rect_free_surface_inertia(tl, tb);
    add(
        "остойчивость",
        "ΔGM свободной поверхности = i/V",
        "м",
        hydrostatics::free_surface_correction(fs, L * B * T),
        (tl * tb.powi(3) / 12.0) / (L * B * T),
        1e-14,
    );

    // ---------- ПРОЧНОСТЬ ----------
    let t_plate = 0.01;
    let shell = thin_wall_uniform(&rect, t_plate).unwrap();
    let i_an = t_plate * B * D * D / 2.0 + t_plate * D.powi(3) / 6.0;
    add(
        "прочность",
        "тонкостенный I = t·b·h²/2 + t·h³/6",
        "м⁴",
        shell.i_about_x,
        i_an,
        1e-12,
    );
    add(
        "прочность",
        "Z = I/(h/2)",
        "м³",
        shell.z_deck,
        i_an / (D / 2.0),
        1e-12,
    );

    let q0 = 1e5_f64;
    let k = std::f64::consts::TAU / L;
    let xs: Vec<f64> = (0..=200).map(|i| L * i as f64 / 200.0).collect();
    let u: Vec<f64> = xs.iter().map(|x| q0 * (k * x).cos()).collect();
    let (_, mom) =
        shipyard_core::structure::shear_moment(&xs, &u, IntegrationRule::Simpson).unwrap();
    let m_mid_exact = 2.0 * q0 / (k * k);
    // Ошибка ~1.6e-8 отн. — это двойное кумулятивное интегрирование Симпсоном.
    add(
        "прочность",
        "M на миделе = 2q₀/k² (эпюра)",
        "Н·м",
        mom[100],
        m_mid_exact,
        1e-7 * m_mid_exact,
    );

    let hull21 = Hull::barge("Баржа-21", L, B, D, 21);
    let loads = vec![
        PointLoad::from_mass(-L / 2.0, m * 0.45),
        PointLoad::from_mass(L / 2.0, m * 0.45),
    ];
    let model = BeamModel::from_hull(
        &hull21,
        &WaterPlane::upright(T),
        &SeaSurface::Calm,
        &loads,
        RHO_SEAWATER,
        RULE,
    )
    .unwrap();
    let rep = model.analyze(RULE).unwrap();
    let mid = rep.x.len() / 2;
    add(
        "прочность",
        "σ = M/Z на миделе",
        "Па",
        rep.sigma_deck[mid],
        -rep.moment[mid] / shell.z_deck,
        1e-3,
    );

    // ---------- ЗАТОПЛЕНИЕ ----------
    let (tl2, tb2, h0) = (4.0_f64, 3.0_f64, 2.0_f64);
    let (cd, hole) = (0.7_f64, 0.02_f64);
    let mut net = FloodingNetwork::new(0.0);
    let tank = net
        .add_compartment(Compartment::new("Танк", tl2, tb2, 0.0, 3.0).with_water(tl2 * tb2 * h0));
    net.add_opening(
        Opening::new(
            "Дно",
            Port::Compartment(tank),
            Port::Sea,
            hole,
            0.0,
            OpeningKind::Valve,
        )
        .with_cd(cd),
    );
    let t_an = 2.0 * tl2 * tb2 * h0.sqrt() / (cd * hole * (2.0 * GRAVITY).sqrt());
    let dt = 0.02;
    let mut t_num = 0.0;
    while net.compartments[tank].water > 1e-4 && t_num < 2.0 * t_an {
        net.step(dt);
        t_num += dt;
    }
    add(
        "затопление",
        "время слива (Торричелли)",
        "с",
        t_num,
        t_an,
        0.01 * t_an,
    );

    let (cl, cb, ch, sea) = (4.0_f64, 5.0_f64, 3.0_f64, 3.0_f64);
    let mut sealed = FloodingNetwork::new(sea);
    let sc = sealed.add_compartment(Compartment::new("Герметичный", cl, cb, 0.0, ch).sealed());
    sealed.breach(sc, 0.05, 0.0);
    sealed.run(600.0, 0.05);
    let v = cl * cb * ch;
    let fe = |w: f64| {
        w / (cl * cb) + (P_ATM * (v / (v - w)).powf(AIR_GAMMA) - P_ATM) / (RHO_SEAWATER * GRAVITY)
            - sea
    };
    let (mut a, mut b) = (0.0, v * 0.999);
    for _ in 0..200 {
        let mid = 0.5 * (a + b);
        if fe(mid) > 0.0 {
            b = mid
        } else {
            a = mid
        }
    }
    add(
        "затопление",
        "воздушный карман: объём воды",
        "м³",
        sealed.compartments[sc].water,
        0.5 * (a + b),
        1e-3 * v,
    );

    let (cd2, area2, qp, sea2) = (0.7_f64, 0.03_f64, 0.05_f64, 2.0_f64);
    let mut pumped = FloodingNetwork::new(sea2);
    let pc = pumped.add_compartment(Compartment::new("Машинное", 6.0, 6.0, 0.0, 3.0));
    pumped.breach(pc, area2, 0.0);
    pumped.openings[0].cd = cd2;
    pumped.add_pump(Pump::new("Насос", pc, Port::Sea, qp, 5_000.0));
    pumped.set_pump_on("Насос", true);
    pumped.run(4800.0, 0.1);
    let dh2 = (qp / (cd2 * area2)).powi(2) / (2.0 * GRAVITY);
    add(
        "затопление",
        "насос держит уровень = z_моря − Δh",
        "м",
        pumped.compartments[pc].level(),
        sea2 - dh2,
        0.02 * dh2,
    );

    // ---------- СИМУЛЯЦИЯ ----------
    let mut world =
        ShipWorld::at_equilibrium(barge(), mp, RHO_SEAWATER, 1.0 / 240.0, RULE).unwrap();
    add(
        "симуляция",
        "равновесная осадка = m/(ρLB)",
        "м",
        world.draft(),
        m / (RHO_SEAWATER * L * B),
        1e-8,
    );
    let t_heave = std::f64::consts::TAU * (m / (RHO_SEAWATER * GRAVITY * L * B)).sqrt();
    world.body.position.z += 0.15;
    let z_eq = -T + KG;
    let dts = world.clock.dt;
    let mut prev = world.body.position.z - z_eq;
    let mut cross: Vec<f64> = Vec::new();
    for i in 0..(20.0 / dts) as usize {
        world.step();
        let z = world.body.position.z - z_eq;
        if prev < 0.0 && z >= 0.0 {
            cross.push((i as f64 + (-prev / (z - prev))) * dts);
        }
        prev = z;
    }
    let periods: Vec<f64> = cross.windows(2).map(|w| w[1] - w[0]).collect();
    let t_num = periods.iter().sum::<f64>() / periods.len().max(1) as f64;
    add(
        "симуляция",
        "период качки 2π√(m/ρgA)",
        "с",
        t_num,
        t_heave,
        0.02 * t_heave,
    );

    let mut damped =
        ShipWorld::at_equilibrium(barge(), mp, RHO_SEAWATER, 1.0 / 240.0, RULE).unwrap();
    damped.damping.linear.z = Damping::heave_fraction(m, RHO_SEAWATER, L * B, 0.5);
    damped.body.position.z += 0.3;
    damped.run(60.0);
    add(
        "симуляция",
        "затухание к аналитической осадке",
        "м",
        damped.draft(),
        T,
        1e-3,
    );

    // ---------- ВОЛНЕНИЕ (Герстнер) ----------
    // Золотые значения вычислены независимо (Python, замкнутые формулы) для одной
    // монохроматической компоненты: λ=12 м, θ=0, A=0.5 м, Q=0.6, φ=0; ω=√(g·k).
    let wf = WaveField::monochromatic(12.0, 0.0, 0.5, 0.6, 0.0);
    add(
        "волнение",
        "η(2,0,0) = A·cos(k·x)",
        "м",
        wf.elevation(2.0, 0.0, 0.0),
        0.25000000000000006,
        1e-12,
    );
    add(
        "волнение",
        "displacement_x(2,0,0) Герстнер",
        "м",
        wf.displacement(2.0, 0.0, 0.0)[0],
        2.2598076211353315,
        1e-12,
    );
    add(
        "волнение",
        "normal_z(2,0,0) аналитическая",
        "—",
        wf.normal(2.0, 0.0, 0.0)[2],
        0.9786112175129585,
        1e-12,
    );
    add(
        "волнение",
        "орбитальная v_z(2,0,0) = ∂η/t",
        "м/с",
        wf.orbital_velocity(2.0, 0.0, 0.0)[2],
        0.9812062027857336,
        1e-12,
    );
    add(
        "волнение",
        "η(0,0,1) = A·cos(−ω)",
        "м",
        wf.elevation(0.0, 0.0, 1.0),
        -0.32027041506887327,
        1e-12,
    );

    // ---------- УДАР / ЗАТОПЛЕНИЕ (ПАКЕТ 003) ----------
    // Эталонный сценарий: баржа 20×6×3, три отсека, попадание 20 кг · 300 м/с
    // в борт среднего отсека (снаряд, сталь 12 мм). Часть проверок — замкнутые
    // формулы (радиус пробоя, Торричелли, число отсеков); времена затопления и
    // потеря GM — золотые регрессионные значения связанной симуляции (6DOF + граф).
    {
        let hull = barge();
        let mp = MassProperties::new(mass(), KG);
        let mut w = ShipWorld::at_equilibrium(hull, mp, RHO_SEAWATER, 1.0 / 120.0, RULE).unwrap();
        w.damping.linear.z = Damping::heave_fraction(mass(), RHO_SEAWATER, L * B, 0.5);
        w.damping.angular.x = 3e6;
        let mut net = FloodingNetwork::new(T);
        let l = L / 3.0;
        net.add_compartment(Compartment::new("Корма", l, B, 0.0, D).at_x(-L / 2.0));
        net.add_compartment(Compartment::new("Средний", l, B, 0.0, D).at_x(-L / 2.0 + l));
        net.add_compartment(Compartment::new("Нос", l, B, 0.0, D).at_x(-L / 2.0 + 2.0 * l));
        net.add_bulkhead(Bulkhead::new("ПБ-1", 0, 1, 1.5, 0.0));
        net.add_bulkhead(Bulkhead::new("ПБ-2", 1, 2, 1.5, 0.0));
        let mut w = w.with_flooding(net, ImpactMaterials::default());

        let ev = ImpactEvent {
            position: shipyard_core::hydrostatics::Vec3::new(0.0, B / 2.0, 0.5),
            normal: shipyard_core::hydrostatics::Vec3::new(0.0, 1.0, 0.0),
            velocity_ms: shipyard_core::hydrostatics::Vec3::new(0.0, -300.0, 0.0),
            mass_kg: 20.0,
            shape: ImpactShape::Shell,
            timestamp_s: 0.0,
        };
        let out = w.queue_impact(ev).unwrap();
        let primary = out.breaches.iter().find(|b| b.primary).unwrap();

        // Радиус главной пробоины — замкнутая формула (независимый эталон).
        let e_primary =
            ev.normal_energy() * (1.0 - ImpactField::default().fragment_energy_fraction);
        let r_analytic = Compartment::puncture_radius(
            e_primary,
            &ImpactMaterials::default().hull,
            ImpactMaterials::default().hull_thickness_m,
            ev.shape.form_factor(),
        );
        add(
            "удар",
            "радиус главной пробоины (энергия → дыра)",
            "м",
            primary.radius_m,
            r_analytic,
            1e-12,
        );
        // Число пробитых отсеков: главный + два соседа (конструкция конуса).
        add(
            "удар",
            "пробито отсеков (главный + 2 соседа)",
            "шт",
            out.breached_compartments.len() as f64,
            3.0,
            0.0,
        );

        // Начальный приток — Торричелли по главной пробоине (независимый эталон).
        w.step();
        let q_num = w.flooding.as_ref().unwrap().breach_inflow();
        let dh0 = T - 0.0; // уровень моря 1 м, вода в отсеке ещё ~0
        let q_analytic = 0.7 * primary.area_m2 * (2.0 * GRAVITY * dh0).sqrt();
        add(
            "удар",
            "начальный приток (Торричелли)",
            "м³/с",
            q_num,
            q_analytic,
            0.05 * q_analytic,
        );

        // Связанная симуляция: время до 70% заполнения среднего и до Critical.
        let dt = w.clock.dt;
        let mut t70 = f64::NAN;
        let mut gm_loss70 = f64::NAN;
        let mut tcrit = f64::NAN;
        for _ in 0..(3000.0 / dt) as usize {
            w.step();
            let net = w.flooding.as_ref().unwrap();
            let fill = net.compartments[1].fill_fraction();
            if t70.is_nan() && fill >= 0.70 {
                t70 = w.clock.time();
                let fs = net.free_surface_moment_sum();
                gm_loss70 =
                    shipyard_core::hydrostatics::free_surface_correction(fs, w.last_hydro.volume);
            }
            if tcrit.is_nan() && w.hull_status == HullStatus::Critical {
                tcrit = w.clock.time();
                break;
            }
        }
        println!(
            "[сценарий удара] t70={t70:.10} с, gm_loss70={gm_loss70:.10} м, tcrit={tcrit:.10} с"
        );
        // Золотые регрессионные значения связанной симуляции (зафиксированы один раз,
        // сверяются при каждом прогоне; физика внутри проверяется аналитикой выше).
        add(
            "удар",
            "время до 70% среднего отсека",
            "с",
            t70,
            649.0666666667,
            0.01,
        );
        add(
            "удар",
            "потеря GM на свободные поверхности (70%)",
            "м",
            gm_loss70,
            1.4215058930,
            1e-4,
        );
        add(
            "удар",
            "время до Critical (потеря запаса)",
            "с",
            tcrit,
            1238.0500000000,
            0.01,
        );
    }

    // ---------- ПРОЧНОСТЬ / РАЗЛОМ / REPLAY (ПАКЕТ 004) ----------
    // Эталонный сценарий: баржа 20×6×3 с ослабленной серединой (обшивка 1 мм, шов 0.3),
    // груз по концам → перегиб. Разрыв только там, где σ > ultimate (не заскриптован).
    // Часть проверок — аналитика (масса сегментов, наследование скорости), часть —
    // золотые регрессионные (разлом в слабой зоне, replay покадрово).
    {
        use shipyard_core::hydrostatics::Vec3;
        use shipyard_core::simulation::{record, replay, BlackBox, ReplayInput, ScheduledInput};
        use shipyard_core::structure::DamageKind;

        let weak_world = |with_flood: bool| -> ShipWorld {
            let mut hull = Hull::barge("Слабая баржа", L, B, D, 21);
            for f in &mut hull.frames[9..=11] {
                f.plate_thickness = 0.001;
                f.weld_quality = 0.3;
            }
            let mp = MassProperties::new(mass(), KG);
            let w = ShipWorld::at_equilibrium(hull, mp, RHO_SEAWATER, 1.0 / 120.0, RULE).unwrap();
            let cargo = vec![
                PointLoad::from_mass(-L / 2.0, mass() * 0.5),
                PointLoad::from_mass(L / 2.0, mass() * 0.5),
            ];
            let w = if with_flood {
                let mut net = FloodingNetwork::new(T);
                let l = L / 3.0;
                net.add_compartment(Compartment::new("Корма", l, B, 0.0, D).at_x(-L / 2.0));
                net.add_compartment(Compartment::new("Средний", l, B, 0.0, D).at_x(-L / 2.0 + l));
                net.add_compartment(Compartment::new("Нос", l, B, 0.0, D).at_x(-L / 2.0 + 2.0 * l));
                w.with_flooding(net, ImpactMaterials::default())
            } else {
                w
            };
            w.with_structure(cargo).unwrap()
        };

        // 1. Разрыв только в ослабленной зоне (σ > ultimate), не заскриптован.
        let mut w = weak_world(false);
        w.step();
        let st = w.structure.as_ref().unwrap();
        let out_of_zone = st
            .log
            .iter()
            .filter(|e| !(9..=11).contains(&e.station_index))
            .count();
        let rupt_in_zone = st
            .log
            .iter()
            .filter(|e| e.kind == DamageKind::Rupture && (9..=11).contains(&e.station_index))
            .count();
        let max_u = st.last_report.as_ref().unwrap().max_utilization;
        add(
            "прочность",
            "повреждений вне ослабленной зоны",
            "шт",
            out_of_zone as f64,
            0.0,
            0.0,
        );
        add(
            "прочность",
            "разрыв в слабой зоне (σ>ultimate)",
            "шт",
            (rupt_in_zone >= 1) as u64 as f64,
            1.0,
            0.0,
        );
        add(
            "прочность",
            "использование прочности > предела",
            "шт",
            (max_u > 1.0) as u64 as f64,
            1.0,
            0.0,
        );
        println!("[сценарий разлома] max_utilization={max_u:.6}, разрывов в зоне={rupt_in_zone}, станции разрыва={:?}", st.beam.rupture_stations());

        // 2. Разрыв сечения открывает пробоину по линии разрыва → затопление.
        let mut wf = weak_world(true);
        wf.step();
        let has_breach = wf
            .flooding
            .as_ref()
            .unwrap()
            .openings
            .iter()
            .any(|o| o.kind == OpeningKind::Breach);
        add(
            "прочность",
            "пробоина по линии разрыва открыта",
            "шт",
            has_breach as u64 as f64,
            1.0,
            0.0,
        );
        wf.run(5.0);
        let water = wf.flooding.as_ref().unwrap().total_water();
        add(
            "прочность",
            "затопление после разрыва (вода>0)",
            "шт",
            (water > 0.0) as u64 as f64,
            1.0,
            0.0,
        );
        println!("[сценарий разлома] вода после разрыва={water:.6} м³");

        // 3. Кинематика разлома: масса сегментов = вес балки/g; скорость v + ω×r.
        let mut wk = weak_world(false);
        wk.step();
        wk.body.velocity = Vec3::new(1.0, 0.0, -0.5);
        wk.body.angular_velocity = Vec3::new(0.0, 0.1, 0.0);
        let segs = wk.breakup_segments();
        let seg_mass: f64 = segs.iter().map(|s| s.mass_kg).sum();
        let stk = wk.structure.as_ref().unwrap();
        let xs: Vec<f64> = stk.beam.stations.iter().map(|s| s.x).collect();
        let wpm: Vec<f64> = stk.beam.stations.iter().map(|s| s.weight_per_m).collect();
        let full_mass = hydrostatics::integrate(&xs, &wpm, RULE).unwrap() / GRAVITY;
        add(
            "прочность",
            "масса сегментов = вес балки/g",
            "кг",
            seg_mass,
            full_mass,
            1e-6 * full_mass,
        );
        let mut v_err = 0.0_f64;
        for s in &segs {
            let cg = Vec3::new(s.cg_ship[0], s.cg_ship[1], s.cg_ship[2]);
            let cgw = wk.origin_world() + wk.body.orientation.transform_vector(&cg);
            let vexp = wk.body.velocity + wk.body.angular_velocity.cross(&(cgw - wk.body.position));
            v_err = v_err
                .max((s.velocity[0] - vexp.x).abs())
                .max((s.velocity[1] - vexp.y).abs())
                .max((s.velocity[2] - vexp.z).abs());
        }
        add(
            "прочность",
            "наследование скорости сегментов (v+ω×r)",
            "м/с",
            v_err,
            0.0,
            1e-9,
        );

        // 4. Replay: покадровая хеш-сверка двух прогонов (удар + прочность + затопление).
        let build_replay = || weak_world(true);
        let inputs = vec![ScheduledInput {
            tick: 0,
            input: ReplayInput::Impact(ImpactEvent {
                position: Vec3::new(0.0, B / 2.0, 0.5),
                normal: Vec3::new(0.0, 1.0, 0.0),
                velocity_ms: Vec3::new(0.0, -300.0, 0.0),
                mass_kg: 20.0,
                shape: ImpactShape::Shell,
                timestamp_s: 0.0,
            }),
        }];
        let mut wr = build_replay();
        let log = record(&mut wr, 240, &inputs);
        let v = replay(build_replay, &log);
        add(
            "прочность",
            "replay: покадровых расхождений",
            "шт",
            if v.ok { 0.0 } else { 1.0 },
            0.0,
            0.0,
        );
        add(
            "прочность",
            "replay: тиков сверено",
            "шт",
            v.ticks_compared as f64,
            240.0,
            0.0,
        );

        // 5. Чёрный ящик: кадры + цепочка причин.
        let mut wb = weak_world(true);
        let mut bb = BlackBox::new();
        for _ in 0..120 {
            wb.step();
            bb.record(&wb);
        }
        add(
            "прочность",
            "чёрный ящик: кадров записано",
            "шт",
            bb.frames.len() as f64,
            120.0,
            0.0,
        );
        add(
            "прочность",
            "чёрный ящик: цепочка причин не пуста",
            "шт",
            (!bb.events.is_empty()) as u64 as f64,
            1.0,
            0.0,
        );
        println!(
            "[чёрный ящик] событий={}, кадров={}",
            bb.events.len(),
            bb.frames.len()
        );
    }

    // ---------- ОБЛОМКИ: L1-ДИНАМИКА ФРАГМЕНТОВ (ПАКЕТ 005) ----------
    // После разлома фрагменты — самостоятельные тела: своя плавучесть, затопление,
    // осадка. Сценарий: баржа 20×6×3, ослабленный шпангоут 10 (1 мм, шов 0.3), груз у
    // середины → прогиб; срез каждого обломка уходит под воду → независимое затопление.
    // Контакты обломков (L2/Rapier) — v9, вне пакета.
    {
        use shipyard_core::export::ship_state;
        use shipyard_core::hydrostatics::Vec3;
        use shipyard_core::simulation::{record, replay, BlackBox, DebrisField};

        let debris_world = || -> ShipWorld {
            let mut hull = Hull::barge("Слабая баржа", L, B, D, 21);
            hull.frames[10].plate_thickness = 0.001;
            hull.frames[10].weld_quality = 0.3;
            let mp = MassProperties::new(mass(), KG);
            let mut w =
                ShipWorld::at_equilibrium(hull, mp, RHO_SEAWATER, 1.0 / 120.0, RULE).unwrap();
            w.damping.linear.z = Damping::heave_fraction(mp.mass, RHO_SEAWATER, L * B, 0.5);
            w.damping.angular = Vec3::new(3e6, 3e6, 1e6);
            let mut net = FloodingNetwork::new(T);
            let l = L / 3.0;
            net.add_compartment(Compartment::new("Корма", l, B, 0.0, D).at_x(-L / 2.0));
            net.add_compartment(Compartment::new("Средний", l, B, 0.0, D).at_x(-L / 2.0 + l));
            net.add_compartment(Compartment::new("Нос", l, B, 0.0, D).at_x(-L / 2.0 + 2.0 * l));
            let cargo = vec![
                PointLoad::from_mass(-L / 100.0, mass() * 0.5),
                PointLoad::from_mass(L / 100.0, mass() * 0.5),
            ];
            w.with_flooding(net, ImpactMaterials::default())
                .with_structure(cargo)
                .unwrap()
                .with_breakup()
        };

        // 1. Разлом порождает фрагменты; число = разрезов + 1.
        let mut w = debris_world();
        w.step();
        let field = w.debris.as_ref().expect("разлом должен породить обломки");
        let n = field.fragments.len();
        let cuts = w.structure.as_ref().unwrap().beam.rupture_stations().len();
        add(
            "обломки",
            "число фрагментов = разрезов + 1",
            "шт",
            n as f64,
            (cuts + 1) as f64,
            0.0,
        );
        println!(
            "[сценарий обломков] фрагментов={n}, разрезов={cuts}, разлом в {:.3} с",
            field.broken_at_s
        );

        // 2. Сохранение сухой массы: Σ масс фрагментов = вес балки / g.
        let stk = w.structure.as_ref().unwrap();
        let xs: Vec<f64> = stk.beam.stations.iter().map(|s| s.x).collect();
        let wpm: Vec<f64> = stk.beam.stations.iter().map(|s| s.weight_per_m).collect();
        let full_mass = hydrostatics::integrate(&xs, &wpm, RULE).unwrap() / GRAVITY;
        add(
            "обломки",
            "сохранение сухой массы",
            "кг",
            field.total_dry_mass(),
            full_mass,
            1e-6 * full_mass,
        );

        // 3. Наследование скорости v + ω×r: строим фрагменты напрямую (без интеграции).
        let mut wk = debris_world();
        wk.step();
        wk.body.velocity = Vec3::new(1.0, 0.0, -0.5);
        wk.body.angular_velocity = Vec3::new(0.0, 0.1, 0.0);
        let cuts_k = wk.structure.as_ref().unwrap().beam.rupture_stations();
        let field_k = DebrisField::from_world(&wk, &cuts_k).unwrap();
        let mut v_err = 0.0_f64;
        for f in &field_k.fragments {
            let vexp = wk.body.velocity
                + wk.body
                    .angular_velocity
                    .cross(&(f.body.position - wk.body.position));
            v_err = v_err
                .max((f.body.velocity.x - vexp.x).abs())
                .max((f.body.velocity.y - vexp.y).abs())
                .max((f.body.velocity.z - vexp.z).abs());
        }
        add(
            "обломки",
            "наследование скорости (v+ω×r)",
            "м/с",
            v_err,
            0.0,
            1e-9,
        );

        // 4–5. Независимое затопление и погружение фрагментов через срез.
        let mut ws = debris_world();
        ws.run(30.0);
        let fs = ws.debris.as_ref().unwrap();
        let water = fs.total_water();
        let big_draft = fs.largest().unwrap().draft();
        add(
            "обломки",
            "независимое затопление (вода>0)",
            "шт",
            (water > 0.0) as u64 as f64,
            1.0,
            0.0,
        );
        add(
            "обломки",
            "фрагмент тонет (осадка>T)",
            "шт",
            (big_draft > T + 0.05) as u64 as f64,
            1.0,
            0.0,
        );
        println!("[сценарий обломков] вода={water:.3} м³, осадка крупнейшего={big_draft:.3} м");

        // 6. Детерминизм: два прогона → идентичный state_hash покадрово.
        let mut a = debris_world();
        let mut b = debris_world();
        let mut hash_mismatch = 0.0_f64;
        for _ in 0..720 {
            a.step();
            b.step();
            if a.state_hash() != b.state_hash() {
                hash_mismatch += 1.0;
            }
        }
        add(
            "обломки",
            "детерминизм: расхождений хеша",
            "шт",
            hash_mismatch,
            0.0,
            0.0,
        );

        // 7. Replay через разлом: покадровая хеш-сверка.
        let mut wr = debris_world();
        let log = record(&mut wr, 240, &[]);
        let v = replay(debris_world, &log);
        add(
            "обломки",
            "replay: покадровых расхождений",
            "шт",
            if v.ok { 0.0 } else { 1.0 },
            0.0,
            0.0,
        );
        add(
            "обломки",
            "replay: тиков сверено",
            "шт",
            v.ticks_compared as f64,
            240.0,
            0.0,
        );

        // 8. DTO несёт обломки (для рендера в движке) и статус broken.
        let dto = ship_state(&ws);
        let dto_ok = !dto.debris.is_empty()
            && dto
                .flooding
                .as_ref()
                .map(|f| f.hull_status == "broken")
                .unwrap_or(false);
        add(
            "обломки",
            "DTO: обломки и статус broken",
            "шт",
            dto_ok as u64 as f64,
            1.0,
            0.0,
        );

        // 9. Чёрный ящик: событие разлома + число тел в кадрах.
        let mut wb = debris_world();
        let mut bb = BlackBox::new();
        for _ in 0..120 {
            wb.step();
            bb.record(&wb);
        }
        let breakup_events = bb.events.iter().filter(|e| e.kind == "breakup").count();
        let frag_in_frames = bb.frames.iter().any(|f| f.fragments > 1);
        add(
            "обломки",
            "чёрный ящик: событие разлома",
            "шт",
            (breakup_events >= 1) as u64 as f64,
            1.0,
            0.0,
        );
        add(
            "обломки",
            "чёрный ящик: фрагменты в кадрах",
            "шт",
            frag_in_frames as u64 as f64,
            1.0,
            0.0,
        );
        println!(
            "[обломки чёрный ящик] событий={}, кадров={}",
            bb.events.len(),
            bb.frames.len()
        );
    }

    // ---------- БОРЬБА ЗА ЖИВУЧЕСТЬ: ПРИКАЗЫ С ЗАДЕРЖКОЙ (ПАКЕТ 007) ----------
    // Приказ исполняется в модельном времени через задержку (дверь ~5 с, насос ~10 с,
    // CONTEXT §4.8). Детерминирован, воспроизводится через replay, виден в «чёрном ящике».
    {
        use shipyard_core::simulation::{
            record, replay, BlackBox, Order, ReplayInput, ScheduledInput,
        };

        let dc_world = || -> ShipWorld {
            let hull = Hull::barge("Баржа", L, B, D, 11);
            let mp = MassProperties::new(mass(), KG);
            let w = ShipWorld::at_equilibrium(hull, mp, RHO_SEAWATER, 1.0 / 120.0, RULE).unwrap();
            let mut net = FloodingNetwork::new(T);
            let l = L / 3.0;
            net.add_compartment(Compartment::new("Корма", l, B, 0.0, D).at_x(-L / 2.0));
            net.add_compartment(Compartment::new("Средний", l, B, 0.0, D).at_x(-L / 2.0 + l));
            net.add_compartment(Compartment::new("Нос", l, B, 0.0, D).at_x(-L / 2.0 + 2.0 * l));
            net.add_opening(Opening::new(
                "Пробоина",
                Port::Sea,
                Port::Compartment(1),
                0.5,
                0.0,
                OpeningKind::Breach,
            ));
            net.add_opening(Opening::new(
                "Дверь в нос",
                Port::Compartment(1),
                Port::Compartment(2),
                1.0,
                0.0,
                OpeningKind::Door,
            ));
            net.add_pump(Pump::new("Насос среднего", 1, Port::Sea, 0.5, 5000.0));
            w.with_flooding(net, ImpactMaterials::default())
        };

        // 1. Задержки по умолчанию (CONTEXT §4.8) и исполнение ровно через задержку.
        let door = Order::SetOpening {
            index: 1,
            open: false,
        };
        let mut w = dc_world();
        let exec = w.queue_order(door, door.default_delay_s()).unwrap();
        add(
            "приказы",
            "задержка двери по умолчанию",
            "с",
            exec,
            5.0,
            1e-12,
        );
        add(
            "приказы",
            "задержка насоса по умолчанию",
            "с",
            Order::SetPump { index: 0, on: true }.default_delay_s(),
            10.0,
            1e-12,
        );
        w.run(6.0);
        let closed_after = !w.flooding.as_ref().unwrap().openings[1].open;
        add(
            "приказы",
            "дверь закрыта после задержки",
            "шт",
            closed_after as u64 as f64,
            1.0,
            0.0,
        );

        // 2. Закрытая дверь останавливает переток воды в носовой отсек.
        let mut ws = dc_world();
        ws.queue_order(
            Order::SetOpening {
                index: 1,
                open: false,
            },
            5.0,
        )
        .unwrap();
        ws.run(6.0);
        let bow_6 = ws.flooding.as_ref().unwrap().compartments[2].water;
        ws.run(3.0);
        let bow_9 = ws.flooding.as_ref().unwrap().compartments[2].water;
        add(
            "приказы",
            "переток остановлен после закрытия",
            "шт",
            ((bow_9 - bow_6).abs() < 1e-6) as u64 as f64,
            1.0,
            0.0,
        );
        println!("[приказы] носовой отсек: до={bow_6:.3} после={bow_9:.3} м³");

        // 3. Невалидный индекс отвергается (CoreError, не паника).
        let mut we = dc_world();
        add(
            "приказы",
            "невалидный индекс отвергнут",
            "шт",
            we.queue_order(
                Order::SetOpening {
                    index: 99,
                    open: false,
                },
                5.0,
            )
            .is_err() as u64 as f64,
            1.0,
            0.0,
        );

        // 4. Детерминизм: два прогона с приказами → идентичный хеш покадрово.
        let mut a = dc_world();
        let mut b = dc_world();
        for q in [&mut a, &mut b] {
            q.queue_order(
                Order::SetOpening {
                    index: 1,
                    open: false,
                },
                5.0,
            )
            .unwrap();
            q.queue_order(Order::SetPump { index: 0, on: true }, 10.0)
                .unwrap();
        }
        let mut mism = 0.0_f64;
        for _ in 0..1800 {
            a.step();
            b.step();
            if a.state_hash() != b.state_hash() {
                mism += 1.0;
            }
        }
        add(
            "приказы",
            "детерминизм: расхождений хеша",
            "шт",
            mism,
            0.0,
            0.0,
        );

        // 5. Replay с приказами — покадровая хеш-сверка.
        let inputs = vec![
            ScheduledInput {
                tick: 0,
                input: ReplayInput::Order {
                    order: Order::SetOpening {
                        index: 1,
                        open: false,
                    },
                    delay_s: 5.0,
                },
            },
            ScheduledInput {
                tick: 120,
                input: ReplayInput::Order {
                    order: Order::SetPump { index: 0, on: true },
                    delay_s: 10.0,
                },
            },
        ];
        let mut wr = dc_world();
        let log = record(&mut wr, 1800, &inputs);
        let v = replay(dc_world, &log);
        add(
            "приказы",
            "replay: покадровых расхождений",
            "шт",
            if v.ok { 0.0 } else { 1.0 },
            0.0,
            0.0,
        );
        add(
            "приказы",
            "replay: тиков сверено",
            "шт",
            v.ticks_compared as f64,
            1800.0,
            0.0,
        );

        // 6. Чёрный ящик: событие исполнения приказа в ленте причин.
        let mut wb = dc_world();
        wb.queue_order(
            Order::SetOpening {
                index: 1,
                open: false,
            },
            5.0,
        )
        .unwrap();
        let mut bb = BlackBox::new();
        for _ in 0..1200 {
            wb.step();
            bb.record(&wb);
        }
        let order_events = bb.events.iter().filter(|e| e.kind == "order").count();
        add(
            "приказы",
            "чёрный ящик: событие приказа",
            "шт",
            (order_events >= 1) as u64 as f64,
            1.0,
            0.0,
        );
        println!("[приказы чёрный ящик] событий приказов={order_events}");
    }

    // ---------- ПЛАСТЫРЬ: ЗАДЕЛКА ПРОБОИН С ЗАДЕРЖКОЙ (ПАКЕТ 008) ----------
    // Пластырь уменьшает эффективную площадь пробоины до доли factor (Торричелли
    // Q = Cd·A_eff·√(2gΔh)), исполняется через задержку ~60 с (CONTEXT §4.8).
    {
        use shipyard_core::simulation::{record, replay, Order, ReplayInput, ScheduledInput};

        let patch_world = || -> ShipWorld {
            let hull = Hull::barge("Баржа", L, B, D, 11);
            let mp = MassProperties::new(mass(), KG);
            let w = ShipWorld::at_equilibrium(hull, mp, RHO_SEAWATER, 1.0 / 120.0, RULE).unwrap();
            let mut net = FloodingNetwork::new(T);
            let l = L / 3.0;
            net.add_compartment(Compartment::new("Корма", l, B, 0.0, D).at_x(-L / 2.0));
            net.add_compartment(Compartment::new("Средний", l, B, 0.0, D).at_x(-L / 2.0 + l));
            net.add_compartment(Compartment::new("Нос", l, B, 0.0, D).at_x(-L / 2.0 + 2.0 * l));
            net.add_opening(Opening::new(
                "Пробоина",
                Port::Sea,
                Port::Compartment(1),
                0.5,
                0.0,
                OpeningKind::Breach,
            ));
            net.add_opening(Opening::new(
                "Дверь в нос",
                Port::Compartment(1),
                Port::Compartment(2),
                1.0,
                0.0,
                OpeningKind::Door,
            ));
            w.with_flooding(net, ImpactMaterials::default())
        };

        // 1. Задержка по умолчанию 60 с.
        let patch = Order::PatchBreach {
            index: 0,
            factor: 0.3,
        };
        add(
            "пластырь",
            "задержка по умолчанию",
            "с",
            patch.default_delay_s(),
            60.0,
            1e-12,
        );

        // 2. Приток снижается пропорционально фактору (аналитика Торричелли).
        let mut w = patch_world();
        let q_open = {
            let net = w.flooding.as_ref().unwrap();
            net.opening_flow(&net.openings[0])
        };
        {
            let net = w.flooding.as_mut().unwrap();
            Order::PatchBreach {
                index: 0,
                factor: 0.3,
            }
            .apply(net);
        }
        let q_patched = {
            let net = w.flooding.as_ref().unwrap();
            net.opening_flow(&net.openings[0])
        };
        add(
            "пластырь",
            "приток × фактор (Торричелли)",
            "шт",
            q_patched / q_open,
            0.3,
            1e-9,
        );
        println!("[пластырь] приток: до={q_open:.4} после={q_patched:.4} м³/с (×0.3)");

        // 3. Полная заделка (factor=0) прекращает приток.
        let mut ws = patch_world();
        {
            let net = ws.flooding.as_mut().unwrap();
            Order::PatchBreach {
                index: 0,
                factor: 0.0,
            }
            .apply(net);
        }
        let q_sealed = ws.flooding.as_ref().unwrap().breach_inflow();
        add(
            "пластырь",
            "полная заделка: приток",
            "м³/с",
            q_sealed,
            0.0,
            1e-12,
        );

        // 4. Исполнение ровно через задержку.
        let mut wt = patch_world();
        wt.queue_order(
            Order::PatchBreach {
                index: 0,
                factor: 0.25,
            },
            2.0,
        )
        .unwrap();
        wt.run(1.9);
        let before = wt.flooding.as_ref().unwrap().openings[0].patch_factor;
        wt.run(0.2);
        let after = wt.flooding.as_ref().unwrap().openings[0].patch_factor;
        add("пластырь", "фактор до задержки", "шт", before, 1.0, 0.0);
        add(
            "пластырь",
            "фактор после задержки",
            "шт",
            after,
            0.25,
            1e-12,
        );

        // 5. Валидация: фактор > 1 и пластырь на дверь отвергаются.
        let mut we = patch_world();
        add(
            "пластырь",
            "фактор > 1 отвергнут",
            "шт",
            we.queue_order(
                Order::PatchBreach {
                    index: 0,
                    factor: 1.5,
                },
                60.0,
            )
            .is_err() as u64 as f64,
            1.0,
            0.0,
        );
        add(
            "пластырь",
            "пластырь на дверь отвергнут",
            "шт",
            we.queue_order(
                Order::PatchBreach {
                    index: 1,
                    factor: 0.3,
                },
                60.0,
            )
            .is_err() as u64 as f64,
            1.0,
            0.0,
        );

        // 6. Детерминизм: два прогона с пластырем → идентичный хеш покадрово.
        let mut a = patch_world();
        let mut b = patch_world();
        a.queue_order(
            Order::PatchBreach {
                index: 0,
                factor: 0.3,
            },
            5.0,
        )
        .unwrap();
        b.queue_order(
            Order::PatchBreach {
                index: 0,
                factor: 0.3,
            },
            5.0,
        )
        .unwrap();
        let mut mism = 0.0_f64;
        for _ in 0..1200 {
            a.step();
            b.step();
            if a.state_hash() != b.state_hash() {
                mism += 1.0;
            }
        }
        add(
            "пластырь",
            "детерминизм: расхождений хеша",
            "шт",
            mism,
            0.0,
            0.0,
        );

        // 7. Replay с пластырем — покадровая хеш-сверка.
        let inputs = vec![ScheduledInput {
            tick: 0,
            input: ReplayInput::Order {
                order: Order::PatchBreach {
                    index: 0,
                    factor: 0.3,
                },
                delay_s: 5.0,
            },
        }];
        let mut wr = patch_world();
        let log = record(&mut wr, 1200, &inputs);
        let v = replay(patch_world, &log);
        add(
            "пластырь",
            "replay: покадровых расхождений",
            "шт",
            if v.ok { 0.0 } else { 1.0 },
            0.0,
            0.0,
        );
        add(
            "пластырь",
            "replay: тиков сверено",
            "шт",
            v.ticks_compared as f64,
            1200.0,
            0.0,
        );
    }

    report(&cases);
}

fn report(cases: &[Case]) {
    println!("DIFFERENTIAL HARNESS «Шпангоут»: ядро против аналитических эталонов");
    println!(
        "{:<14} {:<42} {:>14} {:>14} {:>11} {:>10}  статус",
        "группа", "проверка", "численно", "эталон", "ошибка", "допуск"
    );
    println!("{}", "-".repeat(122));
    let mut failed = 0;
    let mut group = "";
    for c in cases {
        if c.group != group {
            group = c.group;
        }
        let status = if c.ok() {
            "OK"
        } else {
            failed += 1;
            "ПРОВАЛ"
        };
        println!(
            "{:<14} {:<42} {:>14.6} {:>14.6} {:>11.2e} {:>10.1e}  {} {}",
            c.group,
            c.name,
            c.numeric,
            c.analytic,
            c.err(),
            c.tol,
            status,
            c.unit
        );
    }
    println!("{}", "-".repeat(122));
    println!("Проверок: {}, провалено: {}", cases.len(), failed);
    if failed > 0 {
        std::process::exit(1);
    }
    println!("Все эталоны сошлись. Физике можно верить.");
}
