# SmartKavach

A smart helmet safety & group riding companion for motorcyclists. SmartKavach pairs a Flutter Android app with a helmet unit built on an ESP32 + MPU6050, combining automatic crash detection (sensor fusion + on-device ML), SOS alerting, and real-time group convoy tracking.

## What it does

- **Live GPS & Speed Tracking** — shows the rider's position on an OpenStreetMap (`flutter_map`) and live speed (`km/h`) using the phone's GPS.
- **Helmet Connection (BLE)** — connects to the helmet's ESP32 over Bluetooth Low Energy and streams live 3-axis gyroscope readings (°/s).
- **Automatic Crash Detection & On-Device ML** — fuses phone accelerometer, phone/helmet gyroscope, and GPS speed drop with a 3-second stillness check, verified by an embedded 2-layer MLP neural network (`MlCrashClassifier`) classifying `Normal Riding`, `Pothole`, `Dropped Phone`, and `Severe Crash`.
- **Crash Simulator & Diagnostics** — interactive in-app panel with preset scenarios (*Crash Preset*, *Pothole*, *Dropped Phone*) and manual sensor sliders to test the ML model live.
- **Manual & Automated SOS** — long-press SOS (or uncancelled crash countdown) sends live location via SMS, calls the primary emergency contact, and notifies fellow group riders.
- **Group Ride & Convoy Sync** — powered by Firebase Realtime Database & Anonymous Auth:
  - **Create a Ride**: pick a destination via address search or map tap (OpenStreetMap Nominatim), and share a 6-character ride code.
  - **Join a Ride**: join with a 6-character code using current GPS or a map/search-picked starting location.
  - **Search Ride & My Ride**: browse active rides or jump back into your current ride.
  - **Live Convoy Map**: real road routes (OSRM) in per-rider colors that merge into the captain's color on shared roads, live status broadcasts (`Riding`, `Break`, `Mechanical`, `Emergency`), stale-rider indicators, and instant in-app **Emergency Alert** popups when any rider triggers SOS or sets `Emergency`.

## Tech stack

| Part | Tech |
|---|---|
| App | Flutter (Android) |
| Location & speed | Phone GPS via `geolocator` |
| Phone motion sensors | `sensors_plus` (accelerometer + gyroscope) |
| Map & geocoding | `flutter_map` (OpenStreetMap) + Nominatim + OSRM |
| Group sync & auth | `firebase_core`, `firebase_database`, `firebase_auth` |
| Helmet link | Bluetooth Low Energy via `flutter_blue_plus` |
| Helmet hardware | ESP32 + MPU6050 (accelerometer + gyroscope) |
| SOS call & SMS | `flutter_phone_direct_caller`, `another_telephony` |
| Local storage | `shared_preferences` |

## Project structure

```text
lib/
  main.dart                     # App entry point, Firebase init, Shell, Ride/Helmet tabs, SOS
  gyro.dart                     # BLE gyroscope feed from the helmet's ESP32
  crash_detector.dart           # Sensor fusion engine (accel + gyro + GPS speed + stillness)
  ml_crash_classifier.dart      # Embedded 21-feature MLP crash classifier
  simulation_panel.dart           # Crash simulator & manual ML diagnostics panel
  models/ride.dart              # Ride, RideMember, and RiderStatus models
  services/
    ride_service.dart           # Firebase Realtime Database group ride sync
    geocoding_service.dart      # OpenStreetMap Nominatim search & reverse geocoding
    routing_service.dart        # OSRM driving route fetcher & rate-limited queue
  pages/
    group_ride_page.dart        # Group landing, Create, Join, Search, My Ride, & active map
    destination_picker_page.dart# Map tap & address search location picker
ml/                             # Python training, feature extraction & Dart export scripts
smartkavach_helmet/             # ESP32 + MPU6050 firmware
```

## Getting started

1. Install Flutter and the Android SDK.
2. Ensure `android/app/google-services.json` and `lib/firebase_options.dart` are configured for your Firebase project (with **Anonymous Auth** and **Realtime Database** enabled).
3. Clone the repo and run:
   ```bash
   flutter pub get
   flutter run
   ```
4. For the helmet unit: open `smartkavach_helmet/smartkavach_helmet.ino` in the Arduino IDE, wire an MPU6050 to an ESP32 (`VCC→3V3`, `GND→GND`, `SDA→GPIO21`, `SCL→GPIO22`, `AD0→GND`), and upload.

### Permissions required (Android)

Location, Bluetooth (`BLUETOOTH_SCAN`, `BLUETOOTH_CONNECT`), Internet, Phone, and SMS (`SEND_SMS`) — see `android/app/src/main/AndroidManifest.xml`.
