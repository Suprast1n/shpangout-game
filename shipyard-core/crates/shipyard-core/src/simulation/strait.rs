//! Один двусторонний контракт на существующем судне. Геометрия пролива
//! одновременно служит для карты, дна, берегового контакта и допуска груза.
use super::{CapeMoorings, CoastalDepth, CoastalLand, DepthChart, HoldKind, HoldLayout, HoldOrder, HoldZones, ShipWorld};
use crate::{geometry::Hull, hydrostatics::Vec3};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct StraitSpec {
    pub shores: Vec<Vec<[f64; 2]>>,
    pub bank: DepthChart,
    /// Центры двух стенок, обе обращены к +Y, вдоль X.
    pub berths: [[f64; 2]; 2],
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[repr(u8)]
pub enum StraitStage { SteelReady, SteelOnboard, CoalReady, CoalOnboard }

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub enum StraitOrder { Load(HoldLayout), Deliver, Cancel }

#[derive(Debug, Clone, PartialEq)]
pub struct Strait {
    pub land: CoastalLand,
    pub depth: CoastalDepth,
    pub coal_moorings: CapeMoorings,
    pub stage: StraitStage,
    pub completed: u32,
    berths: [[f64; 2]; 2],
    island: [f64; 2],
    hull_center: f64,
    outline: Vec<Vec3>,
}

impl Strait {
    pub fn new(spec: StraitSpec, hull: &Hull) -> Option<Self> {
        if spec.shores.len()!=2 || spec.berths.iter().flatten().any(|v| !v.is_finite() || v.abs()>100_000.)
            || (spec.berths[0][0]-spec.berths[1][0]).abs()<500.0
        { return None; }
        let land=CoastalLand::new(hull,&spec.shores)?;
        let depth=CoastalDepth::new(spec.bank,hull)?;
        let coal_moorings=CapeMoorings::new(hull,spec.berths[1])?;
        let island=spec.shores[0].iter().fold([0.0,0.0],|[x,y],p|[x+p[0],y+p[1]])
            .map(|v|v/spec.shores[0].len() as f64);
        Some(Self { land,depth,coal_moorings,stage:StraitStage::SteelReady,completed:0,berths:spec.berths,island,
            hull_center:hull.frames.first()?.station+hull.length()*0.5,
            outline:super::FreeQuay::hull_outline(hull) })
    }

    pub fn alongside(&self, world: &ShipWorld) -> Option<usize> {
        let b=&world.body;
        if b.velocity.x.hypot(b.velocity.y)>0.35 || b.angular_velocity.z.abs()>0.025 { return None; }
        let fwd=b.orientation.transform_vector(&Vec3::x());
        if fwd.x.abs()<0.97 || b.orientation.transform_vector(&Vec3::z()).z<0.7 { return None; }
        let o=world.origin_world();
        let mid=o+fwd*self.hull_center;
        self.berths.iter().position(|[x,y]| {
            if (mid.x-x).abs()>165.0 || (mid.y-y).abs()>85.0 { return false; }
            let mut gap=f64::INFINITY;
            for local in &self.outline {
                let p=o+b.orientation.transform_vector(local);
                if (p.x-x).abs()>159.0 { return false; }
                gap=gap.min(p.y-y);
            }
            (-0.15..=16.0).contains(&gap)
        })
    }

    /// Понижение скорости ветра в подветренной части острова.
    /// Поток направлен по ветру; волну, течение и сопротивление воды это не меняет.
    pub fn sheltered_wind(&self, pos: Vec3, wind: Vec3) -> Vec3 {
        if wind.norm_squared()<1e-8 { return wind; }
        let delta=Vec3::new(pos.x-self.island[0],pos.y-self.island[1],0.);
        let dir=wind.normalize();
        let downwind=delta.dot(&dir);
        if !(80. ..=700.).contains(&downwind) { return wind; }
        let cross=(delta-dir*downwind).norm();
        let smooth=|v: f64| { let t=v.clamp(0.0,1.0); t*t*(3.0-2.0*t) };
        let hide=smooth((downwind-80.0)/90.0)*smooth((700.0-downwind)/430.0)
            *smooth(1.0-cross/(150.0+0.12*downwind));
        wind*(1.0-0.64*hide)
    }

    pub(super) fn hash_into(&self, mut add: impl FnMut(u64)) {
        add(0x535452414954);
        for v in self.berths.into_iter().flatten().chain(self.island) { add(v.to_bits()); }
        add(self.stage as u64);
        add(u64::from(self.completed));
        self.land.hash_into(&mut add);
        self.depth.hash_into(&mut add);
        // Старые рейсы пролива без тросов сохраняют прежние хеши.
        if self.coal_moorings.attached() {
            add(0x434f414c4c494e45);
            self.coal_moorings.hash_into(add);
        }
    }
}

impl ShipWorld {
    pub fn set_strait(&mut self, spec: StraitSpec) -> bool {
        if self.strait.is_some() || self.free_quay.is_none() || self.port_trial.is_some() { return false; }
        self.strait=Strait::new(spec,&self.hull);
        self.strait.is_some()
    }

    pub fn set_coal_mooring(&mut self, end: usize, secure: bool) -> bool {
        if self.debris.is_some() || (secure && self.cape_moorings.as_ref().is_some_and(CapeMoorings::attached)) {
            return false;
        }
        let origin = self.origin_world();
        self.strait.as_mut().is_some_and(|s| s.coal_moorings.set_line(end, secure, &self.body, origin))
    }

    pub fn strait_hatch_open(&self) -> bool {
        let Some(zones)=HoldZones::for_hull(&self.hull) else { return false; };
        self.flooding.as_ref().is_some_and(|net|net.openings.iter()
            .any(|o|o.profile_hatch==Some(zones.hatch_index) && o.open))
    }

    pub fn order_strait(&mut self, order: StraitOrder) -> bool {
        let Some(s)=self.strait.as_ref() else { return false; };
        let Some(berth)=s.alongside(self) else { return false; };
        if !self.strait_hatch_open() { return false; }
        use StraitOrder::{Cancel, Deliver, Load};
        use StraitStage::*;
        let has_cargo=self.working_hold.manifest.is_some();
        let (hold, next, completed)=match (s.stage,berth,order,has_cargo) {
            (SteelReady,0,Load(layout),false) => (HoldOrder::Load{kind:HoldKind::Steel,layout},SteelOnboard,false),
            (SteelOnboard,1,Deliver,true) => (HoldOrder::Unload{delivered:true},CoalReady,false),
            (SteelOnboard,0,Cancel,true) => (HoldOrder::Unload{delivered:false},SteelReady,false),
            (CoalReady,1,Load(layout),false) => (HoldOrder::Load{kind:HoldKind::Coal,layout},CoalOnboard,false),
            (CoalOnboard,0,Deliver,true) => (HoldOrder::Unload{delivered:true},SteelReady,true),
            (CoalOnboard,1,Cancel,true) => (HoldOrder::Unload{delivered:false},CoalReady,false),
            _=>return false,
        };
        if !self.apply_hold_order(hold) { return false; }
        if let Some(s)=self.strait.as_mut() {
            s.stage=next;
            if completed { s.completed=s.completed.saturating_add(1); }
        }
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{flooding::{FloodingNetwork, ImpactMaterials}, hydrostatics::{design_float, IntegrationRule}};
    use crate::simulation::{record,replay,ReplayInput,ScheduledInput};

    fn freighter() -> ShipWorld {
        let hull=Hull::from_json(include_str!("../../../../../shipyard-godot/blueprints/cargo_steamer.json")).unwrap();
        let (_, mass)=design_float(&hull).unwrap();
        let rule=IntegrationRule::for_stations(&hull.stations());
        let w=ShipWorld::at_equilibrium(hull,mass,crate::RHO_SEAWATER,1./120.,rule)
            .unwrap().with_structure(vec![]).unwrap();
        let flood=FloodingNetwork::from_design(&w.hull,w.draft()).unwrap();
        w.with_flooding(flood,ImpactMaterials::default())
    }

    fn spec() -> StraitSpec {
        StraitSpec {
            berths: [[-2300.,-200.],[-5100.,-200.]],
            shores: vec![vec![[-3900.,200.],[-3500.,200.],[-3500.,520.],[-3900.,520.]],
                vec![[-5260.,-200.],[-4940.,-200.],[-4940.,-600.],[-5260.,-600.]]],
            bank: DepthChart{center:[-3700.,0.],half:[430.,132.],apron:[72.,51.],
                channel:[-32.,30.,35.],depths:[44.,4.65,8.5]},
        }
    }

    fn at(w: &mut ShipWorld, x: f64, y: f64) {
        let o=w.origin_world();
        w.body.position+=Vec3::new(x-o.x,y-o.y,0.);
        w.body.velocity=Vec3::zeros();
        w.body.angular_velocity=Vec3::zeros();
    }

    fn open(w: &mut ShipWorld, value: bool) {
        let id=HoldZones::for_hull(&w.hull).unwrap().hatch_index;
        let hatch=w.flooding.as_mut().unwrap().openings.iter_mut()
            .find(|o|o.profile_hatch==Some(id)).unwrap();
        hatch.open=value;
    }

    fn prepare() -> ShipWorld {
        let mut w=freighter();
        assert!(w.set_free_quay(&[[0.,-40.],[0.,40.]]));
        assert!(w.set_strait(spec()));
        at(&mut w,-2300.,-188.);
        w
    }

    #[test]
    fn both_legs_pay_only_at_the_right_dock_and_use_the_working_hold() {
        let mut w=prepare();
        let order=StraitOrder::Load(HoldLayout::Balanced);
        let dry=w.mass.mass;
        open(&mut w,false);
        assert!(!w.order_strait(order));
        open(&mut w,true);
        w.body.velocity.x=0.36;
        assert!(!w.order_strait(order));
        w.body.velocity.x=0.;
        assert!(w.order_strait(order));
        assert_eq!(w.mass.mass-dry,320_000.);
        assert!(!w.order_strait(StraitOrder::Deliver));
        assert!(!w.order_working_hold(HoldOrder::Unload{delivered:true}));
        at(&mut w,-3700.,-32.);
        assert!(!w.order_strait(StraitOrder::Deliver));
        let s=w.strait.as_ref().unwrap();
        assert!(s.depth.measure(&w.body,w.origin_world(),w.water_level).unwrap().clearance>2.0);
        at(&mut w,-5100.,-188.);
        open(&mut w,false);
        assert!(!w.order_strait(StraitOrder::Deliver));
        open(&mut w,true);
        assert!(w.order_strait(StraitOrder::Deliver));
        assert_eq!(w.working_hold.earnings,1600);
        assert!(!w.order_strait(StraitOrder::Deliver));
        assert!(w.order_strait(order));
        assert_eq!(w.working_hold.manifest.unwrap().kind, HoldKind::Coal);
        assert_eq!(w.mass.mass-dry,200_000.);
        assert!(w.order_strait(StraitOrder::Cancel));
        assert_eq!(w.working_hold.earnings,1600);
        assert!(w.order_strait(order));
        at(&mut w,-2300.,-188.);
        assert!(w.order_strait(StraitOrder::Deliver));
        assert_eq!(w.mass.mass,dry);
        assert_eq!(w.working_hold.earnings,2200);
        assert_eq!(w.strait.as_ref().unwrap().completed,1);
        assert!(!w.order_strait(StraitOrder::Deliver));
    }

    #[test]
    fn coal_lines_attach_only_at_coal_and_replay_through_let_go() {
        let mut w=prepare();
        assert!(!w.set_coal_mooring(0,true));
        assert!(w.set_cape_berth(spec().berths[0]));
        at(&mut w,-2300.,-188.6);
        assert!(w.set_cape_mooring(0,true));
        at(&mut w,-5100.,-188.6);
        assert!(!w.set_coal_mooring(0,true));
        assert!(w.set_cape_mooring(0,false));
        let build=|| {
            let mut w=prepare();
            at(&mut w,-5100.,-188.6);
            w
        };
        let mut w=build();
        let log=record(&mut w,165,&[
            ScheduledInput{tick:0,input:ReplayInput::CoalMooring{end:0,secure:true}},
            ScheduledInput{tick:0,input:ReplayInput::CoalMooring{end:1,secure:true}},
            ScheduledInput{tick:90,input:ReplayInput::CoalMooring{end:0,secure:false}},
        ]);
        let s=w.strait.as_ref().unwrap();
        let [bow,stern]=s.coal_moorings.samples(&w.body,w.origin_world());
        assert!(bow.rest_length.is_none() && stern.rest_length.is_some());
        assert!(replay(build,&log).ok);
    }

    #[test]
    fn cargo_stage_returns_on_replay_and_island_shelter_depends_on_direction() {
        let mut w=prepare();
        let mut copy=prepare();
        open(&mut w,true);
        open(&mut copy,true);
        let log=record(&mut w,240,&[ScheduledInput{tick:0,
            input:ReplayInput::StraitOrder(StraitOrder::Load(HoldLayout::Aft))}]);
        assert_eq!(w.strait.as_ref().unwrap().stage,StraitStage::SteelOnboard);
        assert!(replay(||copy,&log).ok);
        let s=w.strait.as_ref().unwrap();
        let [x,y]=s.island;
        let wind=Vec3::new(0.,-10.,0.);
        let lee=Vec3::new(x,y-270.,0.);
        assert!((s.sheltered_wind(lee,wind).norm()-3.6).abs()<1e-10);
        assert_eq!(s.sheltered_wind(lee,-wind),-wind);
        assert_eq!(s.sheltered_wind(lee+Vec3::x()*400.,wind),wind);
    }
}
