# SmartKavach

A smart helmet safety & group riding companion for motorcyclists. SmartKavach pairs a Flutter Android app with a helmet unit built on an ESP32 + MPU6050, combining automatic crash detection (sensor fusion + on-device ML), SOS alerting, and real-time group convoy tracking.

---

## Key Features

### 1. Live Telemetry & Helmet Link
- **Live GPS & Speed Tracking**: Displays the rider's live position on an OpenStreetMap (`flutter_map`) and real-time speed (`km/h`) using the phone's GPS (`geolocator`).
- **Helmet Connection (BLE)**: Connects to the helmet's ESP32 over Bluetooth Low Energy (`flutter_blue_plus`) and streams live 3-axis gyroscope readings (`°/s`).

### 2. Automatic Crash Detection & On-Device ML
- **Multi-Sensor Fusion (`CrashDetector`)**:
  - **Impact**: Phone accelerometer spike `≥ 3.0g`.
  - **Tumble**: Phone/helmet gyroscope spike `≥ 200 °/s`.
  - **Deceleration**: GPS speed drop `≥ 15 km/h` within `2 seconds`.
  - **Stillness**: Rider remains motionless (`1.0g ± 0.35g` and `< 25 °/s` gyro) for `3 seconds`.
- **On-Device Neural Network (`MlCrashClassifier`)**:
  - Embedded 2-layer MLP (`64 → 32` hidden units) exported from Python (`ml/export_dart_model.py`).
  - Computes **21 statistical & kinematic features** over a 50-sample sliding window of `[ax, ay, az, gx, gy, gz, speedKmh]`.
  - Classifies events into `Normal Riding`, `Pothole`, `Dropped Phone`, and `Severe Crash` with confidence & per-class probabilities.
- **Crash Simulator & Diagnostics (`SimulationPanel`)**:
  - Preset scenarios (*Crash Preset*, *Pothole*, *Dropped Phone*) to demonstrate true positives and false-positive filtering.
  - Manual **Speed**, **Impact G**, and **Gyro** sliders with a **Test ML Model with These Readings** button.

### 3. Manual & Automated SOS
- **SOS Alerting**: Long-pressing the SOS button (or an uncancelled crash countdown) sends the rider's live GPS coordinates via SMS (`another_telephony`) and places a direct phone call (`flutter_phone_direct_caller`) to up to 3 saved emergency contacts.
- **Group Emergency Broadcast**: Triggering SOS while in a group ride automatically sets the rider's group status to `emergency` and pops up an **Emergency Alert** dialog on all fellow riders' devices.

### 4. Group Ride & Convoy Sync
- **Create a Ride**: Enter your name and ride name, pick a destination via address search or map tap (OpenStreetMap Nominatim), and share the generated 6-character ride code.
- **Join a Ride**: Join using a 6-character code with either **Use current location** or **Choose on map / search** (locking your map-picked marker so GPS doesn't overwrite it).
- **Search Ride & My Ride**: Browse active rides and their codes, or jump back into your currently joined/created ride.
- **Real Road Routes & Merging**: Fetches driving routes from OSRM (`router.project-osrm.org`), renders each rider's route in a distinct color, and merges shared road segments into a single line in the **captain's (leader's) color**.
- **Live Status & Stale Indicators**: Broadcast `Riding`, `Break`, `Mechanical`, or `Emergency` to the group; riders inactive for `> 60s` are greyed out with `"Last seen X min ago"`.

---

## Firebase Architecture

SmartKavach uses **Firebase Anonymous Authentication** and **Firebase Realtime Database** for real-time multi-device group ride sync:

- **Authentication**: On startup, `main.dart` initializes Firebase (`DefaultFirebaseOptions.currentPlatform`) and signs the user in anonymously (`FirebaseAuth.instance.signInAnonymously()`). The resulting `auth.uid` is used as the rider's unique `memberId` and `leaderId`.
- **Realtime Database Schema**:
  ```text
  rides/
    <6-char-code>/
      name: string
      leaderId: string          # auth.uid of the ride creator
      createdAt: timestamp
      members/
        <uid>/
          name: string
          role: "leader" | "member"
          lat: number
          lng: number
          sourceLat: number
          sourceLng: number
          destLat: number
          destLng: number
          destName: string      # optional human-readable destination
          status: "riding" | "break" | "mechanical" | "emergency"
          updatedAt: number     # epoch ms
  ```
- **Recommended Security Rules** (Firebase Console → Realtime Database → Rules):
  ```json
  {
    "rules": {
      "rides": {
        ".read": "auth != null",
        "$rideCode": {
          ".read": "auth != null",
          ".write": "auth != null && (!data.exists() || data.child('leaderId').val() == auth.uid)",
          "members": {
            "$uid": {
              ".write": "auth != null && auth.uid == $uid"
            }
          }
        }
      }
    }
  }
  ```

---

## Tech Stack

| Part | Tech |
|---|---|
| App | Flutter (Android) |
| Location & speed | Phone GPS via `geolocator` |
| Phone motion sensors | `sensors_plus` (accelerometer + gyroscope) |
| Map, geocoding & routing | `flutter_map` (OpenStreetMap) + Nominatim + OSRM |
| Group sync & auth | `firebase_core`, `firebase_database`, `firebase_auth` |
| Helmet link | Bluetooth Low Energy via `flutter_blue_plus` |
| Helmet hardware | ESP32 + MPU6050 (accelerometer + gyroscope) |
| SOS call & SMS | `flutter_phone_direct_caller`, `another_telephony` |
| Local storage | `shared_preferences` |

---

## Project Structure

```text
lib/
  main.dart                      # App entry point, Firebase init/auth, Shell, Ride/Helmet tabs, SOS
  gyro.dart                      # BLE gyroscope feed from the helmet's ESP32
  crash_detector.dart            # Sensor fusion engine (accel + gyro + GPS speed + stillness)
  ml_crash_classifier.dart       # Embedded 21-feature MLP crash classifier
  simulation_panel.dart            # Crash simulator & manual ML diagnostics panel
  models/ride.dart               # Ride, RideMember, and RiderStatus models
  services/
    ride_service.dart            # Firebase Realtime Database group ride sync
    geocoding_service.dart       # OpenStreetMap Nominatim search & reverse geocoding
    routing_service.dart         # OSRM driving route fetcher & rate-limited queue
  pages/
    group_ride_page.dart         # Group landing, Create, Join, Search, My Ride, & active map
    destination_picker_page.dart # Map tap & address search location picker
ml/                              # Python training, feature extraction & Dart export scripts
smartkavach_helmet/              # ESP32 + MPU6050 firmware
```

---

## Getting Started

1. Install Flutter and the Android SDK.
2. Configure Firebase:
   - Place `google-services.json` in `android/app/` and ensure `lib/firebase_options.dart` is generated.
   - Enable **Anonymous** sign-in in Firebase Authentication.
   - Enable **Realtime Database** and publish the security rules above.
3. Install dependencies and run on an Android device:
   ```bash
   flutter pub get
   flutter run
   ```
4. For the helmet unit: open `smartkavach_helmet/smartkavach_helmet.ino` in the Arduino IDE, wire an MPU6050 to an ESP32 (`VCC→3V3`, `GND→GND`, `SDA→GPIO21`, `SCL→GPIO22`, `AD0→GND`), and upload.

### Permissions Required (Android)
Location, Bluetooth (`BLUETOOTH_SCAN`, `BLUETOOTH_CONNECT`), Internet, Phone, and SMS (`SEND_SMS`) — see `android/app/src/main/AndroidManifest.xml`.
