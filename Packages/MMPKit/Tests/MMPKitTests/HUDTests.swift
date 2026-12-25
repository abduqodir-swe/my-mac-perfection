import AppKit
import SwiftUI
import Testing
@testable import Notch

@Suite("HUD") @MainActor
struct HUDTests {
    private func defaults(_ values: [String: Any]) -> UserDefaults {
        let name = "mmp.tests.hud.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        for (k, v) in values { d.set(v, forKey: k) }
        return d
    }

    @Test("Hybrid colour: white up to 75%, yellow up to 90%, red above, tolerant to read-back noise")
    func zones() {
        #expect(HUDInk.zone(0) == .calm)
        #expect(HUDInk.zone(0.75) == .calm)
        #expect(HUDInk.zone(0.7500012) == .calm)
        #expect(HUDInk.zone(0.76) == .high)
        #expect(HUDInk.zone(0.90) == .high)
        #expect(HUDInk.zone(0.91) == .peak)
        #expect(HUDInk.zone(1) == .peak)
    }

    @Test("Whole-scale hybrid paints everything by level, zones paint each part by its place")
    func hybridModes() {
        var look = HUDLook()
        #expect(HUDInk(look, value: 0.95, tint: .blue).color(at: 0.1) == HUDInk.peak)
        look.zones = true
        #expect(HUDInk(look, value: 0.95, tint: .blue).color(at: 0.1) == .white)
        #expect(HUDInk(look, value: 0.95, tint: .blue).tip == HUDInk.peak)
        look.hybrid = false
        look.color = .tint
        #expect(HUDInk(look, value: 0.95, tint: .blue).tip == .blue)
    }

    @Test("The rim goes around the chin: flat without it, down to its tip with it, straight when it does not fit")
    func rimAroundChin() {
        let rect = CGRect(x: 0, y: 0, width: 400, height: 36)
        func rim(_ chin: CGFloat, in rect: CGRect) -> CGRect {
            IslandRimShape(ear: 7, bottom: 14, chin: chin).path(in: rect).boundingRect
        }
        #expect(rim(0, in: rect).maxY == 36)
        #expect(abs(rim(19, in: rect).maxY - 55) < 0.01)
        #expect(rim(19, in: CGRect(x: 0, y: 0, width: 90, height: 36)).maxY == 36)
    }

    @Test("Battery is the other way round: low is red")
    func batteryColours() {
        let look = HUDLook()
        #expect(HUDInk(look, value: 0.10, battery: true, tint: .blue).tip == HUDInk.peak)
        #expect(HUDInk(look, value: 0.25, battery: true, tint: .blue).tip == HUDInk.high)
        #expect(HUDInk(look, value: 0.95, battery: true, tint: .blue).tip == HUDInk.charged)
    }

    @Test("Defaults are the chosen ones, unknown values fall back to them")
    func readsSettings() {
        #expect(HUDLook(defaults([:])) == HUDLook())
        #expect(HUDLook().form == .digit && HUDLook().place == .bottom && HUDLook().arrival == .instant)
        let l = HUDLook(defaults([HUDLook.formKey: "ring", HUDLook.glowKey: "nope", HUDLook.hybridKey: false]))
        #expect(l.form == .ring && l.glow == .strong && !l.hybrid)
    }

    @Test("Looks that cannot show an event give way to the capsule in the same place")
    func fitting() {
        var look = HUDLook()
        look.place = .right
        for form in [HUDForm.vertical, .edge] {
            look.form = form
            #expect(look.fitting(.volume(0.5, muted: false)).form == form)
            #expect(look.fitting(.headphones(80)).form == .capsule)
            #expect(look.fitting(.headphones(80)).place == .right)
        }
        look.form = .edge
        #expect(look.fitting(.volume(0.5, muted: true)).form == .capsule)
        look.form = .bar
        #expect(look.withoutIsland.form == .capsule && look.withoutIsland.place == .top)
    }

    @Test("Toast window stays on its screen, clear of the notch and of the Dock")
    func placement() {
        let f = NSRect(x: 1470, y: -200, width: 1512, height: 982), v = NSRect(x: 1470, y: -130, width: 1512, height: 875)
        for form in HUDForm.allCases where !form.inIsland {
            for place in HUDPlace.allCases {
                var look = HUDLook()
                look.form = form
                look.place = place
                let (r, _) = HUDToast.place(look, frame: f, visible: v, notch: 32)
                #expect(f.contains(r), "\(form) \(place)")
            }
        }
        var look = HUDLook()
        look.place = .top
        #expect(HUDToast.place(look, frame: f, visible: v, notch: 32).1.top >= 37)
        look.place = .bottom
        #expect(HUDToast.place(look, frame: f, visible: v, notch: 32).1.bottom >= 94)
    }

    @Test("Island wings keep their old meaning")
    func wings() {
        #expect(HUDEvent.volume(0.5, muted: false).wings.trailing == .meter(0.5))
        #expect(HUDEvent.charge(.plugged, percent: 80).wings.trailing == .text("80%"))
        #expect(HUDEvent.charge(.plugged, percent: 80).wings.battery == nil)
        #expect(HUDEvent.headphones(72).wings.battery == 72)
        if case .text? = HUDEvent.volume(0.5, muted: true).wings.trailing {} else { Issue.record("muted must be text") }
    }

    @Test("Mascot reacts to every HUD event the same way in and out of the island")
    func mascotReactions() {
        func mood(_ e: HUDEvent) -> BulkMood? { IslandModel.mascotReaction(to: e.wings) }
        #expect(mood(.volume(0.5, muted: false)) == .volume)
        #expect(mood(.volume(0.5, muted: true)) == .volume)
        #expect(mood(.brightness(0.3)) == .volume)
        #expect(mood(.charge(.plugged, percent: 40)) == .charge)
        #expect(mood(.charge(.limit, percent: 80)) == .charge)
        #expect(mood(.charge(.full, percent: 100)) == .full)
        #expect(mood(.charge(.low, percent: 20)) == .low20)
        #expect(mood(.charge(.critical, percent: 5)) == .low)
        #expect(mood(.charge(.unplugged, percent: 50)) == .nod)
        #expect(mood(.headphones(80)) == .pods)
    }

    private func power(_ percent: Int, ac: Bool) -> PowerState {
        PowerState(onAC: ac, charging: ac, percent: percent, hasBattery: true)
    }

    @Test("Charge events: cable in and out, and each level only when it is crossed")
    func chargeEvents() {
        let p = ChargePrefs()
        #expect(p.mood(from: power(64, ac: false), to: power(64, ac: true)) == .plugged)
        #expect(p.mood(from: power(100, ac: false), to: power(100, ac: true)) == .full)
        #expect(p.mood(from: power(64, ac: true), to: power(64, ac: false)) == .unplugged)
        #expect(p.mood(from: power(79, ac: true), to: power(80, ac: true)) == .limit)
        #expect(p.mood(from: power(80, ac: true), to: power(81, ac: true)) == nil)
        #expect(p.mood(from: power(99, ac: true), to: power(100, ac: true)) == .full)
        #expect(p.mood(from: power(21, ac: false), to: power(20, ac: false)) == .low)
        #expect(p.mood(from: power(20, ac: false), to: power(19, ac: false)) == nil)
        #expect(p.mood(from: power(6, ac: false), to: power(5, ac: false)) == .critical)
        // Mac проспал оба порога — важнее критический.
        #expect(p.mood(from: power(30, ac: false), to: power(4, ac: false)) == .critical)
    }

    @Test("Switched-off charge events stay silent, custom levels are used and kept in range")
    func chargeSettings() {
        let p = ChargePrefs(defaults([ChargePrefs.plugKey: false, ChargePrefs.limitKey: 70, ChargePrefs.lowOnKey: false, ChargePrefs.criticalKey: 0]))
        #expect(p.mood(from: power(64, ac: false), to: power(64, ac: true)) == nil)
        #expect(p.mood(from: power(69, ac: true), to: power(70, ac: true)) == .limit)
        #expect(p.mood(from: power(21, ac: false), to: power(20, ac: false)) == nil)
        #expect(p.critical == 1)
        #expect(ChargePrefs(defaults([:])) == ChargePrefs())
        #expect(ChargePrefs().style == .stream && ChargePrefs().effect == .sparks)
    }

    @Test("Text never promises what is not known yet")
    func chargeText() {
        #expect(HUDEvent.charge(.plugged, percent: 80, charging: false).note == nil)
        #expect(HUDEvent.charge(.plugged, percent: 80, charging: false).title != HUDEvent.charge(.plugged, percent: 80).title)
        #expect(HUDEvent.charge(.plugged, percent: 64, minutes: 48).note?.contains("48") == true)
        #expect(HUDEvent.charge(.unplugged, percent: 64).note == nil)
        #expect(HUDEvent.charge(.critical, percent: 5).note != nil)
    }

    @Test("HUD stays off for those who had the island off, others get it on")
    func migration() {
        let off = defaults(["module.notch.enabled": false])
        HUDModule.migrate(off)
        #expect(off.object(forKey: "module.hud.enabled") as? Bool == false)
        let kept = defaults(["module.notch.enabled": false, "module.hud.enabled": true])
        HUDModule.migrate(kept)
        #expect(kept.object(forKey: "module.hud.enabled") as? Bool == true)
        let fresh = defaults([:])
        HUDModule.migrate(fresh)
        #expect(fresh.object(forKey: "module.hud.enabled") == nil)
    }
}
