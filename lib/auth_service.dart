import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// User profile representing an authenticated rider or guest session.
class UserProfile {
  final String id;
  final String displayName;
  final String? email;
  final String? photoUrl;
  final String? phoneNumber;
  final bool isGuest;
  final DateTime createdAt;

  const UserProfile({
    required this.id,
    required this.displayName,
    this.email,
    this.photoUrl,
    this.phoneNumber,
    this.isGuest = false,
    required this.createdAt,
  });

  UserProfile copyWith({
    String? id,
    String? displayName,
    String? email,
    String? photoUrl,
    String? phoneNumber,
    bool? isGuest,
    DateTime? createdAt,
  }) =>
      UserProfile(
        id: id ?? this.id,
        displayName: displayName ?? this.displayName,
        email: email ?? this.email,
        photoUrl: photoUrl ?? this.photoUrl,
        phoneNumber: phoneNumber ?? this.phoneNumber,
        isGuest: isGuest ?? this.isGuest,
        createdAt: createdAt ?? this.createdAt,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'displayName': displayName,
        'email': email,
        'photoUrl': photoUrl,
        'phoneNumber': phoneNumber,
        'isGuest': isGuest,
        'createdAt': createdAt.millisecondsSinceEpoch,
      };

  factory UserProfile.fromJson(Map<String, dynamic> json) => UserProfile(
        id: json['id'] as String? ?? 'guest_${DateTime.now().millisecondsSinceEpoch}',
        displayName: json['displayName'] as String? ?? 'Rider',
        email: json['email'] as String?,
        photoUrl: json['photoUrl'] as String?,
        phoneNumber: json['phoneNumber'] as String?,
        isGuest: json['isGuest'] as bool? ?? true,
        createdAt: DateTime.fromMillisecondsSinceEpoch(
          (json['createdAt'] as num?)?.toInt() ?? DateTime.now().millisecondsSinceEpoch,
        ),
      );
}

/// Authentication and Rider Profile Service.
///
/// Supports account registration/sign-in with mobile number + password
/// (Firebase Email/Password auth + local credential fallback), Google Sign-In,
/// and offline guest fallback. Persists profile state locally using [SharedPreferences].
class AuthService {
  AuthService({
    SharedPreferences? prefs,
    GoogleSignIn? googleSignIn,
    FirebaseAuth? firebaseAuth,
    FirebaseDatabase? firebaseDatabase,
  })  : _googleSignIn = googleSignIn ?? GoogleSignIn.instance,
        _injectedAuth = firebaseAuth,
        _injectedDb = firebaseDatabase {
    _prefs = prefs;
  }

  static const String _storageKey = 'smartkavach_user_profile';
  static const String _registeredKey = 'smartkavach_account_registered';
  static const String _localCredsKey = 'smartkavach_local_credentials';

  SharedPreferences? _prefs;
  final GoogleSignIn _googleSignIn;
  final FirebaseAuth? _injectedAuth;
  final FirebaseDatabase? _injectedDb;
  bool _googleSignInInitialized = false;

  UserProfile? _currentUser;
  bool _hasRegisteredAccount = false;
  final StreamController<UserProfile?> _userStreamController =
      StreamController<UserProfile?>.broadcast();

  // Getters
  UserProfile? get currentUser => _currentUser;
  Stream<UserProfile?> get userStream => _userStreamController.stream;
  bool get isAuthenticated => _currentUser != null;
  bool get isGoogleUser => _currentUser != null && !_currentUser!.isGuest;
  bool get hasRegisteredAccount => _hasRegisteredAccount;

  bool get _hasFirebaseApp {
    if (_injectedAuth != null) return true;
    try {
      return Firebase.apps.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  FirebaseAuth? get _auth =>
      _injectedAuth ?? (_hasFirebaseApp ? FirebaseAuth.instance : null);

  FirebaseDatabase? get _db =>
      _injectedDb ?? (_hasFirebaseApp ? FirebaseDatabase.instance : null);

  /// Normalizes a phone number, keeping optional leading `+` and digits.
  static String normalizePhone(String raw) {
    final trimmed = raw.trim();
    final hasPlus = trimmed.startsWith('+');
    final digits = trimmed.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.isEmpty) return '';
    return hasPlus ? '+$digits' : digits;
  }

  /// Derives a deterministic email address for Firebase Email/Password auth
  /// when signing up/in with a mobile number and password.
  static String syntheticEmailForPhone(String phone) {
    final digits = phone.replaceAll(RegExp(r'[^0-9]'), '');
    return 'rider_$digits@riderbeacon.smartkavach.app';
  }

  static String _hashPassword(String phoneDigits, String password) {
    // Deterministic salted hash for offline/fallback credential verification.
    final bytes = utf8.encode('sk_salt:$phoneDigits:$password');
    var h1 = 0x811c9dc5;
    var h2 = 0x9e3779b9;
    for (final b in bytes) {
      h1 ^= b;
      h1 = (h1 * 0x01000193) & 0xffffffff;
      h2 = ((h2 << 5) + h2 + b) & 0xffffffff;
    }
    return '${h1.toRadixString(16).padLeft(8, '0')}${h2.toRadixString(16).padLeft(8, '0')}';
  }

  /// Initializes storage and loads cached profile or creates a guest session.
  Future<UserProfile> init() async {
    _prefs ??= await SharedPreferences.getInstance();
    _hasRegisteredAccount = _prefs?.getBool(_registeredKey) ?? false;

    final rawJson = _prefs?.getString(_storageKey);
    if (rawJson != null && rawJson.isNotEmpty) {
      try {
        final map = jsonDecode(rawJson) as Map<String, dynamic>;
        final profile = UserProfile.fromJson(map);
        if (!profile.isGuest &&
            profile.phoneNumber != null &&
            profile.phoneNumber!.isNotEmpty) {
          _hasRegisteredAccount = true;
        }
        _currentUser = profile;
        _userStreamController.add(profile);
        return profile;
      } catch (e) {
        if (kDebugMode) {
          print('Failed to deserialize stored profile: $e');
        }
      }
    }

    // Default: seamless guest rider session
    final defaultGuest = createDefaultGuest();
    await _saveProfile(defaultGuest);
    return defaultGuest;
  }

  /// Registers a new rider account using Name, Mobile Number, and Password.
  ///
  /// Uses Firebase Email/Password Auth when available and enabled, falling back
  /// gracefully to Firebase Anonymous Auth + local salted credentials if
  /// Firebase Email/Password is disabled or offline. Also persists the profile
  /// locally and attempts a non-fatal sync to Firebase RTDB `users/<uid>`.
  Future<UserProfile> registerWithPhoneAndPassword({
    required String name,
    required String phoneNumber,
    required String password,
    String? email,
  }) async {
    _prefs ??= await SharedPreferences.getInstance();

    final cleanName = name.trim();
    final normalizedPhone = normalizePhone(phoneNumber);
    final digits = normalizedPhone.replaceAll(RegExp(r'[^0-9]'), '');

    if (cleanName.isEmpty) {
      throw ArgumentError('Please enter your name');
    }
    if (digits.length < 7) {
      throw ArgumentError('Please enter a valid mobile number');
    }
    if (password.length < 6) {
      throw ArgumentError('Password must be at least 6 characters');
    }

    final authEmail = (email != null && email.trim().contains('@'))
        ? email.trim()
        : syntheticEmailForPhone(normalizedPhone);

    String uid = 'rider_$digits';
    final auth = _auth;
    if (auth != null) {
      try {
        final cred = await auth.createUserWithEmailAndPassword(
          email: authEmail,
          password: password,
        );
        uid = cred.user?.uid ?? uid;
        try {
          await cred.user?.updateDisplayName(cleanName);
        } catch (_) {}
      } on FirebaseAuthException catch (e) {
        if (e.code == 'email-already-in-use') {
          throw Exception('An account with this mobile number already exists. Please sign in.');
        }
        if (e.code == 'operation-not-allowed' || e.code == 'network-request-failed') {
          // Fallback to anonymous Firebase session so RTDB rides rules (auth != null) still work
          try {
            if (auth.currentUser == null) {
              final anon = await auth.signInAnonymously();
              uid = anon.user?.uid ?? uid;
            } else {
              uid = auth.currentUser!.uid;
            }
          } catch (_) {}
        } else {
          throw Exception(e.message ?? 'Registration failed (${e.code})');
        }
      } catch (_) {
        try {
          if (auth.currentUser == null) {
            final anon = await auth.signInAnonymously();
            uid = anon.user?.uid ?? uid;
          } else {
            uid = auth.currentUser!.uid;
          }
        } catch (_) {}
      }
    }

    // Store local salted credentials for offline / local sign-in support
    await _saveLocalCredential(
      digits: digits,
      name: cleanName,
      phone: normalizedPhone,
      email: authEmail,
      passwordHash: _hashPassword(digits, password),
      uid: uid,
    );

    final profile = UserProfile(
      id: uid,
      displayName: cleanName,
      email: (email != null && email.trim().isNotEmpty) ? email.trim() : null,
      phoneNumber: normalizedPhone,
      isGuest: false,
      createdAt: DateTime.now(),
    );

    await _prefs?.setBool(_registeredKey, true);
    _hasRegisteredAccount = true;
    await _saveProfile(profile);
    await _syncUserToRealtimeDb(profile);
    return profile;
  }

  /// Signs in an existing rider using Mobile Number and Password.
  Future<UserProfile> signInWithPhoneAndPassword({
    required String phoneNumber,
    required String password,
    String? email,
  }) async {
    _prefs ??= await SharedPreferences.getInstance();

    final normalizedPhone = normalizePhone(phoneNumber);
    final digits = normalizedPhone.replaceAll(RegExp(r'[^0-9]'), '');

    if (digits.length < 7) {
      throw ArgumentError('Please enter a valid mobile number');
    }
    if (password.isEmpty) {
      throw ArgumentError('Please enter your password');
    }

    final authEmail = (email != null && email.trim().contains('@'))
        ? email.trim()
        : syntheticEmailForPhone(normalizedPhone);

    String? uid;
    String? displayName;
    var authenticatedViaFirebase = false;

    final auth = _auth;
    if (auth != null) {
      try {
        final cred = await auth.signInWithEmailAndPassword(
          email: authEmail,
          password: password,
        );
        uid = cred.user?.uid;
        displayName = cred.user?.displayName;
        authenticatedViaFirebase = true;
      } on FirebaseAuthException catch (e) {
        if (e.code == 'wrong-password' || e.code == 'invalid-credential') {
          throw Exception('Incorrect mobile number or password.');
        }
        if (e.code != 'operation-not-allowed' &&
            e.code != 'network-request-failed' &&
            e.code != 'user-not-found') {
          throw Exception(e.message ?? 'Sign in failed (${e.code})');
        }
      } catch (_) {}
    }

    final localCred = _readLocalCredential(digits);
    if (!authenticatedViaFirebase) {
      if (localCred == null) {
        throw Exception('No account found for this mobile number. Please create an account.');
      }
      if (localCred['passwordHash'] != _hashPassword(digits, password)) {
        throw Exception('Incorrect mobile number or password.');
      }
      uid = localCred['uid'] as String? ?? 'rider_$digits';
      displayName = localCred['name'] as String?;

      if (auth != null) {
        try {
          if (auth.currentUser == null) {
            final anon = await auth.signInAnonymously();
            uid = anon.user?.uid ?? uid;
          } else {
            uid = auth.currentUser!.uid;
          }
        } catch (_) {}
      }
    }

    // Try loading remote user record if RTDB users/<uid> is readable
    final finalUid = uid ?? 'rider_$digits';
    final remoteData = await _fetchUserFromRealtimeDb(finalUid);

    final resolvedName = (displayName != null && displayName.trim().isNotEmpty)
        ? displayName.trim()
        : (remoteData?['name'] as String?) ??
            (localCred?['name'] as String?) ??
            'Rider';

    final profile = UserProfile(
      id: finalUid,
      displayName: resolvedName,
      email: (email != null && email.trim().isNotEmpty) ? email.trim() : null,
      phoneNumber: (remoteData?['phone'] as String?) ?? normalizedPhone,
      isGuest: false,
      createdAt: DateTime.now(),
    );

    await _prefs?.setBool(_registeredKey, true);
    _hasRegisteredAccount = true;
    await _saveProfile(profile);
    return profile;
  }

  Future<void> _saveLocalCredential({
    required String digits,
    required String name,
    required String phone,
    required String email,
    required String passwordHash,
    required String uid,
  }) async {
    final map = _readAllLocalCredentials();
    map[digits] = {
      'uid': uid,
      'name': name,
      'phone': phone,
      'email': email,
      'passwordHash': passwordHash,
    };
    await _prefs?.setString(_localCredsKey, jsonEncode(map));
  }

  Map<String, dynamic> _readAllLocalCredentials() {
    final raw = _prefs?.getString(_localCredsKey);
    if (raw == null || raw.isEmpty) return {};
    try {
      return Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      return {};
    }
  }

  Map<String, dynamic>? _readLocalCredential(String digits) {
    final all = _readAllLocalCredentials();
    final entry = all[digits];
    if (entry is Map) {
      return Map<String, dynamic>.from(entry);
    }
    return null;
  }

  Future<void> _syncUserToRealtimeDb(UserProfile profile) async {
    final db = _db;
    if (db == null) return;
    try {
      await db.ref('users/${profile.id}').set({
        'name': profile.displayName,
        'phone': profile.phoneNumber,
        if (profile.email != null) 'email': profile.email,
        'updatedAt': ServerValue.timestamp,
      });
    } catch (_) {
      // Non-fatal: RTDB rules may restrict top-level users/ while allowing rides/
    }
  }

  Future<Map<String, dynamic>?> _fetchUserFromRealtimeDb(String uid) async {
    final db = _db;
    if (db == null) return null;
    try {
      final snap = await db.ref('users/$uid').get();
      if (snap.exists && snap.value is Map) {
        return Map<String, dynamic>.from(snap.value as Map);
      }
    } catch (_) {}
    return null;
  }

  /// Creates a default guest rider profile with random handle.
  static UserProfile createDefaultGuest() {
    final rand = math.Random().nextInt(9000) + 1000;
    final id = 'guest_$rand';
    return UserProfile(
      id: id,
      displayName: 'Rider #$rand',
      isGuest: true,
      createdAt: DateTime.now(),
    );
  }

  /// Interactive Google Sign-In.
  Future<UserProfile> signInWithGoogle() async {
    _prefs ??= await SharedPreferences.getInstance();

    try {
      if (!_googleSignInInitialized) {
        await _googleSignIn.initialize();
        _googleSignInInitialized = true;
      }

      final account = await _googleSignIn.authenticate();
      final profile = UserProfile(
        id: account.id,
        displayName: account.displayName?.trim().isNotEmpty == true
            ? account.displayName!
            : account.email.split('@').first,
        email: account.email,
        photoUrl: account.photoUrl,
        phoneNumber: _currentUser?.phoneNumber,
        isGuest: false,
        createdAt: DateTime.now(),
      );

      await _prefs?.setBool(_registeredKey, true);
      _hasRegisteredAccount = true;
      await _saveProfile(profile);
      return profile;
    } catch (e) {
      if (kDebugMode) {
        print('Google Sign-In failed or cancelled: $e');
      }
      rethrow;
    }
  }

  /// Explicitly switches or sets up a guest rider profile.
  Future<UserProfile> signInAsGuest({
    String? customName,
    String? phoneNumber,
  }) async {
    _prefs ??= await SharedPreferences.getInstance();

    final rand = math.Random().nextInt(9000) + 1000;
    final profile = UserProfile(
      id: 'guest_$rand',
      displayName: customName?.trim().isNotEmpty == true
          ? customName!.trim()
          : 'Rider #$rand',
      phoneNumber: phoneNumber?.trim(),
      isGuest: true,
      createdAt: DateTime.now(),
    );

    await _saveProfile(profile);
    return profile;
  }

  /// Updates current user profile attributes (name, phone number, photo).
  Future<UserProfile> updateProfile({
    String? displayName,
    String? phoneNumber,
    String? photoUrl,
  }) async {
    if (_currentUser == null) {
      throw StateError('No active user profile to update.');
    }

    final updated = _currentUser!.copyWith(
      displayName: displayName?.trim().isNotEmpty == true
          ? displayName!.trim()
          : _currentUser!.displayName,
      phoneNumber: phoneNumber != null ? phoneNumber.trim() : _currentUser!.phoneNumber,
      photoUrl: photoUrl ?? _currentUser!.photoUrl,
    );

    await _saveProfile(updated);
    if (displayName?.trim().isNotEmpty == true) {
      try {
        await _auth?.currentUser?.updateDisplayName(updated.displayName);
      } catch (_) {}
    }
    await _syncUserToRealtimeDb(updated);
    return updated;
  }

  /// Signs out and resets to a fresh guest session.
  Future<UserProfile> signOut() async {
    try {
      if (_currentUser != null && !_currentUser!.isGuest) {
        await _googleSignIn.signOut();
      }
    } catch (e) {
      if (kDebugMode) {
        print('Error during Google signOut: $e');
      }
    }

    try {
      await _auth?.signOut();
    } catch (_) {}

    await _prefs?.setBool(_registeredKey, false);
    _hasRegisteredAccount = false;

    final guest = createDefaultGuest();
    await _saveProfile(guest);
    return guest;
  }

  Future<void> _saveProfile(UserProfile profile) async {
    _currentUser = profile;
    _userStreamController.add(profile);
    await _prefs?.setString(_storageKey, jsonEncode(profile.toJson()));
  }

  void dispose() {
    _userStreamController.close();
  }
}
