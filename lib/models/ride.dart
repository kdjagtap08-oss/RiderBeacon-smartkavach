import 'package:latlong2/latlong.dart';

enum RiderStatus {
  riding('Riding', 'riding'),
  onBreak('Break', 'break'),
  mechanical('Mechanical', 'mechanical'),
  emergency('Emergency', 'emergency');

  const RiderStatus(this.label, this.dbValue);
  final String label;
  final String dbValue;

  static RiderStatus fromString(String? value) {
    return RiderStatus.values.firstWhere(
      (e) => e.dbValue == value,
      orElse: () => RiderStatus.riding,
    );
  }
}

class RideMember {
  const RideMember({
    required this.id,
    required this.name,
    required this.role,
    required this.lat,
    required this.lng,
    required this.sourceLat,
    required this.sourceLng,
    required this.destLat,
    required this.destLng,
    required this.status,
    required this.updatedAt,
    this.destName,
    this.phone,
  });

  final String id;
  final String name;
  final String role; // 'leader' | 'member'
  final double lat;
  final double lng;
  final double sourceLat;
  final double sourceLng;
  final double destLat;
  final double destLng;
  final RiderStatus status;
  final int updatedAt;
  final String? destName;
  final String? phone;

  LatLng get position => LatLng(lat, lng);
  LatLng get source => LatLng(sourceLat, sourceLng);
  LatLng get destination => LatLng(destLat, destLng);

  RideMember copyWith({
    String? id,
    String? name,
    String? role,
    double? lat,
    double? lng,
    double? sourceLat,
    double? sourceLng,
    double? destLat,
    double? destLng,
    RiderStatus? status,
    int? updatedAt,
    String? destName,
    String? phone,
  }) {
    return RideMember(
      id: id ?? this.id,
      name: name ?? this.name,
      role: role ?? this.role,
      lat: lat ?? this.lat,
      lng: lng ?? this.lng,
      sourceLat: sourceLat ?? this.sourceLat,
      sourceLng: sourceLng ?? this.sourceLng,
      destLat: destLat ?? this.destLat,
      destLng: destLng ?? this.destLng,
      status: status ?? this.status,
      updatedAt: updatedAt ?? this.updatedAt,
      destName: destName ?? this.destName,
      phone: phone ?? this.phone,
    );
  }

  factory RideMember.fromMap(String id, Map<dynamic, dynamic> map) {
    return RideMember(
      id: id,
      name: (map['name'] as String?) ?? 'Rider',
      role: (map['role'] as String?) ?? 'member',
      lat: (map['lat'] as num?)?.toDouble() ?? 0.0,
      lng: (map['lng'] as num?)?.toDouble() ?? 0.0,
      sourceLat: (map['sourceLat'] as num?)?.toDouble() ?? 0.0,
      sourceLng: (map['sourceLng'] as num?)?.toDouble() ?? 0.0,
      destLat: (map['destLat'] as num?)?.toDouble() ?? 0.0,
      destLng: (map['destLng'] as num?)?.toDouble() ?? 0.0,
      status: RiderStatus.fromString(map['status'] as String?),
      updatedAt: (map['updatedAt'] as num?)?.toInt() ?? 0,
      destName: map['destName'] as String?,
      phone: map['phone'] as String?,
    );
  }

  Map<String, dynamic> toMap() => {
        'name': name,
        'role': role,
        'lat': lat,
        'lng': lng,
        'sourceLat': sourceLat,
        'sourceLng': sourceLng,
        'destLat': destLat,
        'destLng': destLng,
        'status': status.dbValue,
        'updatedAt': updatedAt,
        if (destName != null && destName!.isNotEmpty) 'destName': destName,
        if (phone != null && phone!.isNotEmpty) 'phone': phone,
      };
}

class Ride {
  const Ride({
    required this.code,
    required this.name,
    required this.leaderId,
    required this.members,
  });

  final String code;
  final String name;
  final String leaderId;
  final Map<String, RideMember> members;
}
