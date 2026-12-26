# XAvionics AI ATC — Expert Review Scripts (Spec 6.4)

Baseline reference: FAA Order JO 7110.65BB (Basic w/ Chg 1 & 2, effective 2026-01-22), 14 CFR Part 91/95, and Aeronautical Information Manual (AIM).

This document lists the 40 scripted flights executed automatically by `Tests/ATCPhase6Tests.swift` (`testPhase63_ControllerTestSuite40ScriptedFlightsOffline`) and optionally against live Gemini (`RUN_GEMINI_ATC_SUITE=1`). An instructor (CFII) or ATC controller can review each flight's pilot calls, expected controller actions, and regulatory basis, and record any wording or procedural notes in the Review Sign-Off section below.

---

## IFR Flights (20)

| ID | Scenario | Route / Airports | Pilot Calls Exercised | Regulatory Basis (7110.65BB / CFR / AIM) |
|---|---|---|---|---|
| **IFR-01** | Towered to Towered Full IFR | KGSP → KCLT | CRAFT clearance, Ground taxi, Tower takeoff, Departure check-in, Tower landing, Ground exit/parking | 4-2-1, 3-7-2, 3-9-9, 5-3-1, 3-10-5 |
| **IFR-02** | Untowered to Untowered IFR | KUZA → KSEZ | Untowered clearance w/ release & void time, CTAF self-announce (ATC silent), ground IFR cancellation | 4-3-4, 4-2-10, 4-8-8, AIM 4-1-9 |
| **IFR-03** | Towered to Untowered IFR | KGSP → KUZA | Towered departure clearance, untowered arrival & ground IFR cancellation | 4-2-10, 4-8-8 |
| **IFR-04** | Untowered to Towered IFR | KUZA → KGSP | Untowered release/void time departure, Towered landing clearance | 4-3-4, 3-10-5 |
| **IFR-05** | En-Route Hold & Exit | KGSP → KCLT (SPA) | Holding clearance (cardinal direction matching radial + UTC EFC), exit hold direct | 4-6-4, AIM 5-3-8 |
| **IFR-06** | Missed Approach & Diversion | KGSP → KCLT (alt KAVL) | Missed approach call, full-route diversion clearance to alternate | 4-8-9, 4-2-1 |
| **IFR-07** | IFR Visual Approach | KGSP → KCLT | Field in sight, cleared visual approach | 7-4-1, 7-4-2 |
| **IFR-08** | IFR Contact Approach | KGSP → KCLT | Pilot-requested contact approach (≥1 SM visibility) | 7-4-6 |
| **IFR-09** | IFR Circling Approach | KGSP → KAVL | Circle-to-land request & clearance to active runway | 4-8-6 |
| **IFR-10** | Direct Fix & Own Navigation | KGSP → KCLT (SPA) | Direct fix request, resume own navigation (clears heading) | 4-2-5, 5-6-2 |
| **IFR-11** | Climb Via & Descend Via | KATL → KCLT | SID climb via check-in, STAR descend via crossing restrictions | 4-5-7 |
| **IFR-12** | Amended Route Clearance | KGSP → KRDU | Full-route amended clearance & mandatory readback | 4-2-5 |
| **IFR-13** | Airborne IFR Cancel (VMC) | KGSP → KAVL | Cancel IFR in VMC → "IFR cancellation received, squawk VFR" | 4-2-10 |
| **IFR-14** | Airborne IFR Cancel (IMC) | KGSP → KAVL (400 OVC 1SM) | Cancel IFR in IMC → denied ("Unable, IMC") | 4-2-10, 14 CFR 91.155 |
| **IFR-15** | Altitude Report | KGSP → KCLT | Level altitude report → acknowledged with altimeter/maintain | 4-5-1, 2-7-2 |
| **IFR-16** | Say Again Repeat | KGSP → KCLT | "Say again" repeats last clearance without resetting state | 2-4-17 |
| **IFR-17** | Two-State Handoff | KGSP → KCLT | Readback on old frequency preserves pending handoff; check-in on new completes | 2-1-17 |
| **IFR-18** | Readback Error Loop | KGSP → KCLT | Wrong altitude/squawk readback caught ("verify ...") | 2-4-3, AIM 4-4-7 |
| **IFR-19** | Weather Deviation | KGSP → KCLT | 15° left for weather deviation → approved | 2-6-4 |
| **IFR-20** | Practice Approach & Taxi Back | KGSP → KGSP | Clear of runway, request taxi back to active runway | 3-7-2 |

---

## VFR Flights (15)

| ID | Scenario | Route / Airports | Pilot Calls Exercised | Regulatory Basis (7110.65BB / CFR / AIM) |
|---|---|---|---|---|
| **VFR-01** | Untowered Pattern CTAF | KUZA | CTAF downwind & final calls (no ATC reply; graded for airport start/end, position, runway, intentions) | AIM 4-1-9 |
| **VFR-02** | Towered Pattern & Full Stop | KGSP | Inbound VFR → pattern entry (never "cleared visual approach"), cleared to land | 3-8-1, 3-10-5 |
| **VFR-03** | Touch-and-Go & Closed Traffic | KGSP | Closed-traffic departure, touch-and-go clearance | 3-8-1, 3-10-5 |
| **VFR-04** | Stop-and-Go & The Option | KGSP | Stop-and-go clearance, cleared for the option | 3-8-1 |
| **VFR-05** | Low Approach & Short Approach | KGSP | Low approach clearance, short approach approval | 3-8-1 |
| **VFR-06** | Line Up and Wait | KGSP | Holding short ready for departure → LUAW / takeoff | 3-9-4, 3-9-9 |
| **VFR-07** | Runway Crossing & Hold Short | KGSP | Ground taxi & explicit runway crossing / hold-short instruction | 3-7-2 |
| **VFR-08** | Class Bravo Transition | KGSP → KCLT | Request Class Bravo transition → explicit "cleared into the Class Bravo" | 7-9-2, 14 CFR 91.131 |
| **VFR-09** | Class Charlie Arrival | KUZA → KGSP | Approach check-in → two-way radio comms with callsign | 7-8-2, 14 CFR 91.130 |
| **VFR-10** | Class Delta Arrival | KGSP → KPDK | Tower check-in → two-way comms & pattern entry | 3-8-1, 14 CFR 91.129 |
| **VFR-11** | VFR Flight Following Lifecycle | KGSP → KAVL | Request FF → discrete squawk → cancel FF ("radar service terminated, squawk VFR") | 7-6-1, 5-1-13 |
| **VFR-12** | Ground VFR Flight Following | KGSP → KCLT | Towered ramp request for VFR flight following → squawk & departure freq | 7-6-1 |
| **VFR-13** | Special VFR Clearance | KGSP (2SM BKN007) | Pilot-requested Special VFR → "maintain Special VFR, clear of clouds" | 7-5-1, 14 CFR 91.157 |
| **VFR-14** | Towered VFR Go-Around | KGSP | Pilot announces going around → Tower acknowledges & sequences pattern | 3-8-1 |
| **VFR-15** | Wind Check & Unknown Call | KGSP | Wind check returns real wind; garbled call returns "say again / say request" | 3-9-1, 2-4-17 |

---

## Emergency & Abnormal Flights (5)

| ID | Scenario | Route / Airports | Pilot Calls Exercised | Regulatory Basis (7110.65BB / CFR / AIM) |
|---|---|---|---|---|
| **EMG-01** | Mayday Engine Failure | KGSP | Mayday engine failure → priority assistance, never "all runways clear" | 10-1-1, 10-2-1 |
| **EMG-02** | Pan-Pan & Unable | KGSP → KCLT | Pan-pan alternator failure + "unable" altitude due to icing | 10-1-1, 2-1-2 |
| **EMG-03** | Lost Comms 7600 & Light Guns | KGSP → KCLT | AVEF + MEA expectation (7600) + Tower light gun signals | 14 CFR 91.185, 3-2-1 |
| **EMG-04** | No-Gyro Vectors | KGSP → KCLT | Heading indicator failure → "turn left / turn right / stop turn" vectors | 5-6-2 |
| **EMG-05** | Lost Pilot & VFR-into-IMC | KGSP → KAVL | Lost VFR pilot orienting help + inadvertent IMC wings-level / climb help | 10-2-7, 10-2-8 |

---

## Running the Suite Manually with Live Gemini (Mac)

```bash
RUN_GEMINI_ATC_SUITE=1 GEMINI_API_KEY="your-key" \
  xcodebuild -project XAvionics.xcodeproj -scheme XAvionics \
  -destination "id=<SIMULATOR_UDID>" \
  -only-testing:XAvionicsTests/ATCPhase6Tests/testPhase63_OnlineGeminiSuiteWhenEnabled test
```

## Expert Review Sign-Off (Spec 6.4)

| Reviewer Name / Cert (CFII / ATC) | Date | Flights Reviewed | Wording / Procedural Findings | Status |
|---|---|---|---|---|
| _(Pending owner review)_ | — | IFR-01..20, VFR-01..15, EMG-01..05 | — | Open |
