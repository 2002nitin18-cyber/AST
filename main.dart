import 'dart:async';
import 'dart:ui';
import 'package:flutter/foundation.dart'
    show kIsWeb, defaultTargetPlatform, TargetPlatform;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'firebase_options.dart';

final db = FirebaseFirestore.instance;
final auth = FirebaseAuth.instance;
const joinCode = 'shyambaba';

const kPrimary = Color(0xFF0A6B4B);
const kPrimaryDark = Color(0xFF064E37);
const kAccent = Color(0xFF10B981);
const kBg = Color(0xFFF1F5F3);
const kCard = Colors.white;
const kText = Color(0xFF0F172A);
const kTextMuted = Color(0xFF64748B);
const kDanger = Color(0xFFDC2626);
const kAmber = Color(0xFFD97706);

const kOsmUrl = 'https://tile.openstreetmap.org/{z}/{x}/{y}.png';
const kSatUrl =
    'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}';
const kSatLabelsUrl =
    'https://services.arcgisonline.com/ArcGIS/rest/services/Reference/World_Boundaries_and_Places/MapServer/tile/{z}/{y}/{x}';

bool get isAndroidApp =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

bool isReallyLive(bool active, Timestamp? t) {
  if (!active || t == null) return false;
  return DateTime.now().difference(t.toDate()).inMinutes < 3;
}

String timeAgoLabel(Timestamp? t) {
  if (t == null) return 'no data';
  final diff = DateTime.now().difference(t.toDate());
  if (diff.inSeconds < 60) return 'abhi';
  if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
  if (diff.inHours < 24) return '${diff.inHours}h ago';
  return '${diff.inDays}d ago';
}

String todayKey([DateTime? d]) {
  final dt = d ?? DateTime.now();
  final y = dt.year.toString().padLeft(4, '0');
  final m = dt.month.toString().padLeft(2, '0');
  final day = dt.day.toString().padLeft(2, '0');
  return '$y-$m-$day';
}

String prettyDate(DateTime d) {
  const months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
  ];
  final now = DateTime.now();
  if (todayKey(d) == todayKey(now)) {
    return 'Aaj, ${d.day} ${months[d.month - 1]}';
  }
  return '${d.day} ${months[d.month - 1]} ${d.year}';
}

List<Widget> buildBaseTileLayers(bool isSatellite) {
  if (!isSatellite) {
    return [
      TileLayer(
        urlTemplate: kOsmUrl,
        userAgentPackageName: 'com.example.rickshaw',
      ),
    ];
  }
  return [
    TileLayer(
      urlTemplate: kSatUrl,
      userAgentPackageName: 'com.example.rickshaw',
    ),
    TileLayer(
      urlTemplate: kSatLabelsUrl,
      userAgentPackageName: 'com.example.rickshaw',
    ),
  ];
}

Future<void> initBackgroundService() async {
  if (!isAndroidApp) return;
  try {
    final service = FlutterBackgroundService();
    await service.configure(
      androidConfiguration: AndroidConfiguration(
        onStart: onStart,
        autoStart: true,
        autoStartOnBoot: true,
        isForegroundMode: true,
        initialNotificationTitle: 'Rickshaw Tracker chalu hai',
        initialNotificationContent:
            'Location share ho rahi hai (band karne ke liye OFF dabao)',
        foregroundServiceTypes: [AndroidForegroundType.location],
      ),
      iosConfiguration: IosConfiguration(autoStart: false),
    );
  } catch (_) {}
}

@pragma('vm:entry-point')
void onStart(ServiceInstance service) async {
  DartPluginRegistrant.ensureInitialized();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);

  final user = FirebaseAuth.instance.currentUser;
  if (user == null) {
    await service.stopSelf();
    return;
  }

  try {
    final p = await Geolocator.checkPermission();
    final gps = await Geolocator.isLocationServiceEnabled();
    if (!gps ||
        p == LocationPermission.denied ||
        p == LocationPermission.deniedForever) {
      await service.stopSelf();
      return;
    }
  } catch (_) {
    await service.stopSelf();
    return;
  }

  final fdb = FirebaseFirestore.instance;
  final doc = fdb.doc('drivers/${user.uid}');
  final dn = user.displayName?.trim() ?? '';
  final driverName =
      dn.isNotEmpty ? dn : (user.email?.split('@').first ?? 'Driver');

  double? lastLat;
  double? lastLng;
  DateTime? lastDocWrite;

  Future<void> savePos(Position pos) async {
    final now = DateTime.now();
    final day = todayKey(now);

    if (lastDocWrite == null ||
        now.difference(lastDocWrite!).inSeconds >= 8) {
      lastDocWrite = now;
      await doc.set({
        'name': driverName,
        'active': true,
        'lat': pos.latitude,
        'lng': pos.longitude,
        'time': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    }

    double distM = 0;
    if (lastLat != null && lastLng != null) {
      distM = Geolocator.distanceBetween(
          lastLat!, lastLng!, pos.latitude, pos.longitude);
    }

    if (lastLat == null || distM >= 35) {
      lastLat = pos.latitude;
      lastLng = pos.longitude;
      await doc.collection('days').doc(day).set({
        'name': driverName,
        'date': day,
        'points': FieldValue.arrayUnion([
          {
            'lat': pos.latitude,
            'lng': pos.longitude,
            't': now.millisecondsSinceEpoch,
          }
        ]),
      }, SetOptions(merge: true));
    }
  }

  StreamSubscription<Position>? sub;

  service.on('stop').listen((_) async {
    await sub?.cancel();
    await doc.set({'active': false}, SetOptions(merge: true));
    await service.stopSelf();
  });

  try {
    final first = await Geolocator.getCurrentPosition(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.high,
        timeLimit: Duration(seconds: 15),
      ),
    );
    await savePos(first);
  } catch (_) {}

  sub = Geolocator.getPositionStream(
    locationSettings: const LocationSettings(
      accuracy: LocationAccuracy.high,
      distanceFilter: 20,
    ),
  ).listen(savePos, onError: (_) {});
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);

  if (kIsWeb) {
    try {
      await auth.setPersistence(Persistence.LOCAL);
    } catch (_) {}
  } else {
    unawaited(initBackgroundService());
  }

  runApp(MaterialApp(
    title: 'Rickshaw Tracker',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      useMaterial3: true,
      scaffoldBackgroundColor: kBg,
      colorScheme: ColorScheme.fromSeed(
        seedColor: kPrimary,
        primary: kPrimary,
        surface: kCard,
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: kPrimary,
        foregroundColor: Colors.white,
        elevation: 0,
        centerTitle: false,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: kBg,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: kPrimary, width: 1.6),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: kPrimary,
          foregroundColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 20),
          textStyle: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    ),
    home: StreamBuilder<User?>(
      stream: auth.authStateChanges(),
      builder: (_, s) {
        if (s.connectionState == ConnectionState.waiting) {
          return const LoadingScreen();
        }
        return s.data == null ? const LoginPage() : RoleGate(s.data!);
      },
    ),
  ));
}

class LoadingScreen extends StatelessWidget {
  const LoadingScreen({super.key, this.label = 'Load ho raha hai...'});
  final String label;

  @override
  Widget build(BuildContext c) => Scaffold(
        backgroundColor: kBg,
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 72,
                height: 72,
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [kPrimary, kPrimaryDark],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                  borderRadius: BorderRadius.circular(22),
                  boxShadow: const [
                    BoxShadow(
                        color: Color(0x330A6B4B),
                        blurRadius: 16,
                        offset: Offset(0, 6)),
                  ],
                ),
                child: const Icon(Icons.electric_rickshaw,
                    color: Colors.white, size: 38),
              ),
              const SizedBox(height: 18),
              const SizedBox(
                width: 26,
                height: 26,
                child: CircularProgressIndicator(
                    strokeWidth: 3, color: kPrimary),
              ),
              const SizedBox(height: 12),
              Text(label,
                  style: const TextStyle(color: kTextMuted, fontSize: 14)),
            ],
          ),
        ),
      );
}

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});
  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final name = TextEditingController();
  final email = TextEditingController();
  final pass = TextEditingController();
  final code = TextEditingController();
  bool isSignup = false;
  bool hidePass = true;
  bool busy = false;
  String error = '';

  @override
  void dispose() {
    name.dispose();
    email.dispose();
    pass.dispose();
    code.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    FocusScope.of(context).unfocus();
    setState(() {
      busy = true;
      error = '';
    });
    try {
      if (isSignup) {
        if (name.text.trim().isEmpty) {
          setState(() {
            busy = false;
            error = 'Apna naam likho.';
          });
          return;
        }
        if (code.text.trim().toLowerCase() != joinCode) {
          setState(() {
            busy = false;
            error = 'Join Code galat hai.';
          });
          return;
        }
        final cred = await auth.createUserWithEmailAndPassword(
          email: email.text.trim(),
          password: pass.text,
        );
        await cred.user?.updateDisplayName(name.text.trim());
      } else {
        await auth.signInWithEmailAndPassword(
          email: email.text.trim(),
          password: pass.text,
        );
      }
    } on FirebaseAuthException catch (e) {
      String msg = 'Kuch gadbad hui. Internet aur details check karo.';
      if (e.code == 'email-already-in-use') {
        msg = 'Ye email pehle se bana hai. Login karo.';
      } else if (e.code == 'weak-password') {
        msg = 'Password kam se kam 6 akshar ka rakho.';
      } else if (e.code == 'invalid-email') {
        msg = 'Sahi email likho (jaise naam@gmail.com).';
      } else if (!isSignup) {
        msg = 'Login nahi hua. Email, password aur internet check karo.';
      }
      if (mounted) setState(() => error = msg);
    } catch (_) {
      if (mounted) {
        setState(() => error = 'Internet check karke dobara koshish karo.');
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext c) => Scaffold(
        body: Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              colors: [kPrimary, kPrimaryDark, kBg, kBg],
              stops: [0.0, 0.35, 0.35, 1.0],
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
            ),
          ),
          child: SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding:
                    const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: Column(
                    children: [
                      Container(
                        width: 74,
                        height: 74,
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(24),
                          boxShadow: const [
                            BoxShadow(
                              color: Colors.black26,
                              blurRadius: 18,
                              offset: Offset(0, 6),
                            )
                          ],
                        ),
                        child: const Icon(Icons.electric_rickshaw,
                            size: 42, color: kPrimary),
                      ),
                      const SizedBox(height: 14),
                      const Text(
                        'Rickshaw Tracker',
                        style: TextStyle(
                          fontSize: 27,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                          letterSpacing: 0.2,
                        ),
                      ),
                      const SizedBox(height: 4),
                      const Text(
                        'Live Fleet Tracking & Route History',
                        style: TextStyle(fontSize: 13, color: Colors.white70),
                      ),
                      const SizedBox(height: 28),
                      Container(
                        padding: const EdgeInsets.all(24),
                        decoration: BoxDecoration(
                          color: kCard,
                          borderRadius: BorderRadius.circular(26),
                          boxShadow: const [
                            BoxShadow(
                              color: Color(0x16000000),
                              blurRadius: 28,
                              offset: Offset(0, 10),
                            )
                          ],
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              isSignup ? 'Naya Driver Account' : 'Welcome Back',
                              style: const TextStyle(
                                fontSize: 21,
                                fontWeight: FontWeight.w800,
                                color: kText,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              isSignup
                                  ? 'Apni details aur Join Code daalo'
                                  : 'Aage badhne ke liye login karo',
                              style: const TextStyle(
                                  fontSize: 13, color: kTextMuted),
                            ),
                            const SizedBox(height: 20),
                            if (isSignup) ...[
                              TextField(
                                controller: name,
                                textCapitalization: TextCapitalization.words,
                                decoration: const InputDecoration(
                                  labelText: 'Apna Naam',
                                  prefixIcon: Icon(Icons.person_outline),
                                ),
                              ),
                              const SizedBox(height: 12),
                            ],
                            TextField(
                              controller: email,
                              keyboardType: TextInputType.emailAddress,
                              autocorrect: false,
                              decoration: const InputDecoration(
                                labelText: 'Email',
                                prefixIcon: Icon(Icons.email_outlined),
                              ),
                            ),
                            const SizedBox(height: 12),
                            TextField(
                              controller: pass,
                              obscureText: hidePass,
                              decoration: InputDecoration(
                                labelText: 'Password',
                                prefixIcon: const Icon(Icons.lock_outline),
                                suffixIcon: IconButton(
                                  icon: Icon(hidePass
                                      ? Icons.visibility_outlined
                                      : Icons.visibility_off_outlined),
                                  onPressed: () =>
                                      setState(() => hidePass = !hidePass),
                                ),
                              ),
                            ),
                            if (isSignup) ...[
                              const SizedBox(height: 12),
                              TextField(
                                controller: code,
                                autocorrect: false,
                                decoration: const InputDecoration(
                                  labelText: 'Join Code',
                                  prefixIcon: Icon(Icons.vpn_key_outlined),
                                ),
                              ),
                            ],
                            if (error.isNotEmpty) ...[
                              const SizedBox(height: 12),
                              Container(
                                padding: const EdgeInsets.all(10),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFFFEBEE),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Text(
                                  error,
                                  style: const TextStyle(
                                      color: kDanger, fontSize: 13),
                                ),
                              ),
                            ],
                            const SizedBox(height: 22),
                            SizedBox(
                              height: 52,
                              child: FilledButton(
                                onPressed: busy ? null : submit,
                                child: busy
                                    ? const SizedBox(
                                        width: 22,
                                        height: 22,
                                        child: CircularProgressIndicator(
                                            strokeWidth: 2.5,
                                            color: Colors.white),
                                      )
                                    : Text(
                                        isSignup ? 'Account Banao' : 'Login'),
                              ),
                            ),
                            const SizedBox(height: 10),
                            TextButton(
                              onPressed: busy
                                  ? null
                                  : () => setState(() {
                                        isSignup = !isSignup;
                                        error = '';
                                      }),
                              child: Text(
                                isSignup
                                    ? 'Pehle se account hai? Login karo'
                                    : 'Naya Driver? Account Banao',
                                style: const TextStyle(
                                    color: kPrimary,
                                    fontWeight: FontWeight.w700),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
}

class RoleGate extends StatefulWidget {
  const RoleGate(this.user, {super.key});
  final User user;
  @override
  State<RoleGate> createState() => _RoleGateState();
}

class _RoleGateState extends State<RoleGate> {
  Future<bool>? _isOwnerFuture;

  @override
  void initState() {
    super.initState();
    _loadRole();
  }

  void _loadRole() {
    _isOwnerFuture = db
        .doc('admins/${widget.user.uid}')
        .get()
        .then((s) => s.exists);
  }

  @override
  Widget build(BuildContext c) => FutureBuilder<bool>(
        future: _isOwnerFuture,
        builder: (_, s) {
          if (s.hasError) {
            return Scaffold(
              body: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.wifi_off_rounded,
                          size: 56, color: kTextMuted),
                      const SizedBox(height: 12),
                      const Text(
                        'Internet check karke dobara koshish karo',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 16),
                      ),
                      const SizedBox(height: 16),
                      FilledButton.icon(
                        onPressed: () => setState(_loadRole),
                        icon: const Icon(Icons.refresh),
                        label: const Text('Dobara Try Karo'),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }
          if (!s.hasData) return const LoadingScreen(label: 'Khul raha hai...');
          return s.data! ? const OwnerShell() : DriverPage(widget.user);
        },
      );
}

class DriverPage extends StatefulWidget {
  const DriverPage(this.user, {super.key});
  final User user;
  @override
  State<DriverPage> createState() => _DriverPageState();
}

class _DriverPageState extends State<DriverPage> {
  StreamSubscription<Position>? sub;
  bool on = false;
  bool busy = false;
  String message = '';
  late final doc = db.doc('drivers/${widget.user.uid}');

  String get driverName {
    final dn = auth.currentUser?.displayName?.trim() ??
        widget.user.displayName?.trim() ??
        '';
    if (dn.isNotEmpty) return dn;
    return widget.user.email?.split('@').first ?? 'Driver';
  }

  @override
  void initState() {
    super.initState();
    _checkAndAutoStart();
  }

  Future<void> _checkAndAutoStart() async {
    if (!isAndroidApp) return;
    final service = FlutterBackgroundService();
    final running = await service.isRunning();
    if (running) {
      if (mounted) setState(() => on = true);
      return;
    }
    final p = await Geolocator.checkPermission();
    final gps = await Geolocator.isLocationServiceEnabled();
    if (gps &&
        (p == LocationPermission.always ||
            p == LocationPermission.whileInUse)) {
      await service.startService();
      if (mounted) setState(() => on = true);
    }
  }

  Future<void> start() async {
    setState(() {
      busy = true;
      message = '';
    });
    var p = await Geolocator.checkPermission();
    if (p == LocationPermission.denied) {
      p = await Geolocator.requestPermission();
    }
    final gps = await Geolocator.isLocationServiceEnabled();
    if (!mounted) return;
    if (!gps ||
        p == LocationPermission.denied ||
        p == LocationPermission.deniedForever) {
      setState(() {
        busy = false;
        message = 'GPS on karo aur location Allow karo';
      });
      if (!gps) {
        await Geolocator.openLocationSettings();
      } else {
        await Geolocator.openAppSettings();
      }
      return;
    }

    if (isAndroidApp) {
      await FlutterBackgroundService().startService();
      if (mounted) {
        setState(() {
          on = true;
          busy = false;
        });
      }
      return;
    }

    sub = Geolocator.getPositionStream(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 20,
      ),
    ).listen(
      (pos) => doc.set({
        'name': driverName,
        'active': true,
        'lat': pos.latitude,
        'lng': pos.longitude,
        'time': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true)),
      onError: (_) {
        stop();
        if (mounted) {
          setState(
              () => message = 'Location band ho gayi. Dobara START dabao.');
        }
      },
    );
    setState(() {
      on = true;
      busy = false;
    });
  }

  Future<void> stop() async {
    if (isAndroidApp) {
      FlutterBackgroundService().invoke('stop');
    } else {
      await sub?.cancel();
      sub = null;
      await doc.set({'active': false}, SetOptions(merge: true));
    }
    if (mounted) setState(() => on = false);
  }

  Future<void> confirmLogout() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Logout karein?'),
        content: const Text(
            'Logout karne par dobara Email aur Password daalna padega.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Nahi')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kDanger),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Haan, Logout'),
          ),
        ],
      ),
    );
    if (yes == true) {
      await stop();
      await auth.signOut();
    }
  }

  @override
  Widget build(BuildContext c) {
    final btnColor = on ? kDanger : kPrimary;
    final ringColor =
        on ? const Color(0x26DC2626) : const Color(0x260A6B4B);

    return Scaffold(
      appBar: AppBar(
        title: Text(
          driverName,
          style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
        ),
        actions: [
          IconButton(
            tooltip: 'Logout',
            icon: const Icon(Icons.logout),
            onPressed: confirmLogout,
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
                  decoration: BoxDecoration(
                    color: on
                        ? const Color(0xFFDCFCE7)
                        : const Color(0xFFE2E8F0),
                    borderRadius: BorderRadius.circular(30),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                          color: on ? kAccent : Colors.grey,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        on ? 'LOCATION CHALU HAI' : 'LOCATION BAND HAI',
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 13,
                          color: on ? kPrimaryDark : kTextMuted,
                          letterSpacing: 0.4,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 44),
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: ringColor,
                  ),
                  child: SizedBox.square(
                    dimension: 220,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        shape: const CircleBorder(),
                        backgroundColor: btnColor,
                        elevation: 8,
                      ),
                      onPressed: busy ? null : (on ? stop : start),
                      child: busy
                          ? const CircularProgressIndicator(color: Colors.white)
                          : Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                    on
                                        ? Icons.stop_rounded
                                        : Icons.play_arrow_rounded,
                                    size: 58),
                                const SizedBox(height: 2),
                                Text(
                                  on ? 'OFF' : 'START',
                                  style: const TextStyle(
                                    fontSize: 36,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: 1,
                                  ),
                                ),
                              ],
                            ),
                    ),
                  ),
                ),
                const SizedBox(height: 28),
                Text(
                  message.isNotEmpty
                      ? message
                      : (on
                          ? 'Location share ho rahi hai'
                          : 'Shuru karne ke liye START dabao'),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 15,
                    color: message.isNotEmpty ? kDanger : kTextMuted,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class OwnerShell extends StatefulWidget {
  const OwnerShell({super.key});
  @override
  State<OwnerShell> createState() => _OwnerShellState();
}

class _OwnerShellState extends State<OwnerShell> {
  int tab = 0;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: tab,
        children: const [
          OwnerMapTab(),
          DriversListTab(),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: tab,
        onDestinationSelected: (i) => setState(() => tab = i),
        backgroundColor: kCard,
        elevation: 6,
        indicatorColor: const Color(0xFFD1FAE5),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.map_outlined),
            selectedIcon: Icon(Icons.map, color: kPrimary),
            label: 'Live Map',
          ),
          NavigationDestination(
            icon: Icon(Icons.people_outline),
            selectedIcon: Icon(Icons.people, color: kPrimary),
            label: 'Drivers',
          ),
        ],
      ),
    );
  }
}

class _DriverItem {
  _DriverItem({
    required this.uid,
    required this.name,
    required this.point,
    required this.live,
    required this.time,
  });

  final String uid;
  final String name;
  final LatLng point;
  final bool live;
  final Timestamp? time;
}

class OwnerMapTab extends StatefulWidget {
  const OwnerMapTab({super.key});
  @override
  State<OwnerMapTab> createState() => _OwnerMapTabState();
}

class _OwnerMapTabState extends State<OwnerMapTab> {
  final mapController = MapController();
  final searchCtrl = TextEditingController();
  late final Stream<QuerySnapshot> driversStream =
      db.collection('drivers').snapshots();
  Timer? _tick;
  bool isSatellite = false;
  String query = '';

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    searchCtrl.dispose();
    super.dispose();
  }

  void openDetail(String uid, String name) {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => DriverDetailPage(uid: uid, name: name)),
    );
  }

  void focusDriver(_DriverItem item) {
    FocusScope.of(context).unfocus();
    setState(() {
      query = '';
      searchCtrl.clear();
    });
    mapController.move(item.point, 16.5);
  }

  @override
  Widget build(BuildContext c) => Scaffold(
        appBar: AppBar(
          title: const Text('Live Fleet Map',
              style: TextStyle(fontWeight: FontWeight.w800)),
          actions: [
            IconButton(
              tooltip: 'Logout',
              icon: const Icon(Icons.logout),
              onPressed: () => auth.signOut(),
            ),
          ],
        ),
        body: StreamBuilder<QuerySnapshot>(
          stream: driversStream,
          builder: (_, s) {
            if (s.hasError) {
              return const Center(child: Text('Data nahi mila'));
            }
            final docs = s.data?.docs ?? [];
            final items = <_DriverItem>[];
            final markers = <Marker>[];
            int liveCount = 0;

            for (final d in docs) {
              final data = d.data() as Map<String, dynamic>;
              final lat = data['lat'];
              final lng = data['lng'];
              if (lat is! num || lng is! num) continue;

              final pt = LatLng(lat.toDouble(), lng.toDouble());
              final name = (data['name'] ?? 'Driver').toString();
              final time = data['time'] as Timestamp?;
              final live = isReallyLive(data['active'] == true, time);
              if (live) liveCount++;

              items.add(_DriverItem(
                uid: d.id,
                name: name,
                point: pt,
                live: live,
                time: time,
              ));

              final badgeColor = live ? kAccent : kAmber;
              final statusText = live ? 'LIVE' : timeAgoLabel(time);

              markers.add(
                Marker(
                  point: pt,
                  width: 156,
                  height: 78,
                  child: GestureDetector(
                    onTap: () => openDetail(d.id, name),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 9, vertical: 4),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: live
                                  ? const Color(0x9910B981)
                                  : const Color(0x99D97706),
                              width: 1.4,
                            ),
                            boxShadow: const [
                              BoxShadow(
                                  color: Colors.black26,
                                  blurRadius: 6,
                                  offset: Offset(0, 2))
                            ],
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 7,
                                height: 7,
                                decoration: BoxDecoration(
                                  color: badgeColor,
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 5),
                              Flexible(
                                child: Text(
                                  '$name · $statusText',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: live
                                        ? kPrimaryDark
                                        : const Color(0xFF92400E),
                                    fontSize: 11,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 3),
                        Container(
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            color: live ? kPrimary : const Color(0xFF64748B),
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white, width: 2),
                            boxShadow: const [
                              BoxShadow(color: Colors.black26, blurRadius: 5)
                            ],
                          ),
                          child: const Icon(Icons.electric_rickshaw,
                              size: 19, color: Colors.white),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }

            final q = query.trim().toLowerCase();
            final matches = q.isEmpty
                ? <_DriverItem>[]
                : items
                    .where((e) => e.name.toLowerCase().contains(q))
                    .toList();
            final points = items.map((e) => e.point).toList();

            return Stack(
              children: [
                FlutterMap(
                  mapController: mapController,
                  options: const MapOptions(
                    initialCenter: LatLng(28.7041, 77.1025),
                    initialZoom: 11,
                  ),
                  children: [
                    ...buildBaseTileLayers(isSatellite),
                    MarkerLayer(markers: markers),
                    const SimpleAttributionWidget(
                        source: Text('OpenStreetMap / Esri')),
                  ],
                ),
                // Search bar + results dropdown
                Positioned(
                  top: 12,
                  left: 12,
                  right: 12,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Container(
                        decoration: BoxDecoration(
                          color: kCard,
                          borderRadius: BorderRadius.circular(16),
                          boxShadow: const [
                            BoxShadow(
                                color: Colors.black12,
                                blurRadius: 12,
                                offset: Offset(0, 3))
                          ],
                        ),
                        child: TextField(
                          controller: searchCtrl,
                          onChanged: (v) => setState(() => query = v),
                          decoration: InputDecoration(
                            hintText: 'Driver ka naam search karo...',
                            fillColor: kCard,
                            prefixIcon:
                                const Icon(Icons.search, color: kPrimary),
                            suffixIcon: query.isNotEmpty
                                ? IconButton(
                                    icon: const Icon(Icons.close, size: 18),
                                    onPressed: () => setState(() {
                                      query = '';
                                      searchCtrl.clear();
                                    }),
                                  )
                                : null,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(16),
                              borderSide: BorderSide.none,
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(16),
                              borderSide: BorderSide.none,
                            ),
                          ),
                        ),
                      ),
                      if (q.isNotEmpty)
                        Container(
                          margin: const EdgeInsets.only(top: 6),
                          constraints: const BoxConstraints(maxHeight: 220),
                          decoration: BoxDecoration(
                            color: kCard,
                            borderRadius: BorderRadius.circular(16),
                            boxShadow: const [
                              BoxShadow(color: Colors.black26, blurRadius: 12)
                            ],
                          ),
                          child: matches.isEmpty
                              ? const Padding(
                                  padding: EdgeInsets.all(14),
                                  child: Text(
                                    'Koi driver nahi mila',
                                    style: TextStyle(color: kTextMuted),
                                  ),
                                )
                              : ListView.separated(
                                  shrinkWrap: true,
                                  itemCount: matches.length,
                                  separatorBuilder: (_, __) =>
                                      const Divider(height: 1),
                                  itemBuilder: (_, i) {
                                    final m = matches[i];
                                    return ListTile(
                                      dense: true,
                                      leading: Icon(
                                        Icons.electric_rickshaw,
                                        color: m.live ? kPrimary : kAmber,
                                      ),
                                      title: Text(
                                        m.name,
                                        style: const TextStyle(
                                            fontWeight: FontWeight.w700),
                                      ),
                                      subtitle: Text(m.live
                                          ? 'LIVE'
                                          : 'Last seen ${timeAgoLabel(m.time)}'),
                                      trailing:
                                          const Icon(Icons.my_location, size: 18),
                                      onTap: () => focusDriver(m),
                                    );
                                  },
                                ),
                        ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 7),
                            decoration: BoxDecoration(
                              color: kCard,
                              borderRadius: BorderRadius.circular(24),
                              boxShadow: const [
                                BoxShadow(
                                    color: Colors.black12, blurRadius: 8)
                              ],
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 8,
                                  height: 8,
                                  decoration: BoxDecoration(
                                    color: liveCount > 0
                                        ? kAccent
                                        : Colors.grey,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: 7),
                                Text(
                                  '$liveCount Live · ${items.length} Total',
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w800,
                                      fontSize: 12,
                                      color: kText),
                                ),
                              ],
                            ),
                          ),
                          const Spacer(),
                          _MapTypeToggle(
                            isSatellite: isSatellite,
                            onTap: () =>
                                setState(() => isSatellite = !isSatellite),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                if (points.isNotEmpty)
                  Positioned(
                    right: 14,
                    bottom: 24,
                    child: FloatingActionButton.small(
                      backgroundColor: kCard,
                      foregroundColor: kPrimary,
                      tooltip: 'Sabhi Drivers dikhao',
                      onPressed: () {
                        if (points.length == 1) {
                          mapController.move(points.first, 15);
                        } else {
                          mapController.fitCamera(
                            CameraFit.bounds(
                              bounds: LatLngBounds.fromPoints(points),
                              padding: const EdgeInsets.all(70),
                            ),
                          );
                        }
                      },
                      child: const Icon(Icons.zoom_out_map),
                    ),
                  ),
              ],
            );
          },
        ),
      );
}

class _MapTypeToggle extends StatelessWidget {
  const _MapTypeToggle({required this.isSatellite, required this.onTap});
  final bool isSatellite;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: isSatellite ? kPrimary : kCard,
      borderRadius: BorderRadius.circular(24),
      elevation: 3,
      child: InkWell(
        borderRadius: BorderRadius.circular(24),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                isSatellite ? Icons.map : Icons.satellite_alt,
                size: 16,
                color: isSatellite ? Colors.white : kPrimary,
              ),
              const SizedBox(width: 6),
              Text(
                isSatellite ? 'Normal' : 'Satellite',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: isSatellite ? Colors.white : kText,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class DriversListTab extends StatefulWidget {
  const DriversListTab({super.key});
  @override
  State<DriversListTab> createState() => _DriversListTabState();
}

class _DriversListTabState extends State<DriversListTab> {
  final searchCtrl = TextEditingController();
  Timer? _tick;
  String query = '';

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Sabhi Drivers',
            style: TextStyle(fontWeight: FontWeight.w800)),
        actions: [
          IconButton(
            tooltip: 'Logout',
            icon: const Icon(Icons.logout),
            onPressed: () => auth.signOut(),
          ),
        ],
      ),
      body: StreamBuilder<QuerySnapshot>(
        stream: db.collection('drivers').snapshots(),
        builder: (_, s) {
          if (s.hasError) {
            return const Center(child: Text('Data nahi mila'));
          }
          if (!s.hasData) return const LoadingScreen();
          final docs = s.data!.docs;
          if (docs.isEmpty) {
            return const Center(
              child: Text(
                'Abhi koi driver nahi hai.\nDriver app se START dabate hi yahan dikhega.',
                textAlign: TextAlign.center,
                style: TextStyle(color: kTextMuted),
              ),
            );
          }

          int liveCount = 0;
          for (final d in docs) {
            final data = d.data() as Map<String, dynamic>;
            if (isReallyLive(
                data['active'] == true, data['time'] as Timestamp?)) {
              liveCount++;
            }
          }
          final offCount = docs.length - liveCount;
          final q = query.trim().toLowerCase();
          final filtered = q.isEmpty
              ? docs
              : docs.where((d) {
                  final data = d.data() as Map<String, dynamic>;
                  final name = (data['name'] ?? '').toString().toLowerCase();
                  return name.contains(q);
                }).toList();

          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 14, 14, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: _MiniStat(
                        label: 'Total',
                        value: '${docs.length}',
                        color: kText,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _MiniStat(
                        label: 'Live',
                        value: '$liveCount',
                        color: kPrimary,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _MiniStat(
                        label: 'Offline',
                        value: '$offCount',
                        color: kAmber,
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: TextField(
                  controller: searchCtrl,
                  onChanged: (v) => setState(() => query = v),
                  decoration: InputDecoration(
                    hintText: 'Naam se search karo...',
                    fillColor: kCard,
                    prefixIcon: const Icon(Icons.search, color: kPrimary),
                    suffixIcon: query.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.close, size: 18),
                            onPressed: () => setState(() {
                              query = '';
                              searchCtrl.clear();
                            }),
                          )
                        : null,
                  ),
                ),
              ),
              Expanded(
                child: filtered.isEmpty
                    ? const Center(
                        child: Text(
                          'Is naam ka koi driver nahi mila',
                          style: TextStyle(color: kTextMuted),
                        ),
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.all(14),
                        itemCount: filtered.length,
                        itemBuilder: (_, i) {
                          final d = filtered[i];
                          final data = d.data() as Map<String, dynamic>;
                          final name = (data['name'] ?? 'Driver').toString();
                          final time = data['time'] as Timestamp?;
                          final live =
                              isReallyLive(data['active'] == true, time);
                          final initial =
                              name.isNotEmpty ? name[0].toUpperCase() : 'D';

                          return Card(
                            color: kCard,
                            elevation: 0,
                            margin: const EdgeInsets.only(bottom: 10),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(18),
                              side: const BorderSide(color: Color(0xFFE2E8F0)),
                            ),
                            child: ListTile(
                              contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 16, vertical: 8),
                              leading: CircleAvatar(
                                radius: 24,
                                backgroundColor: live
                                    ? const Color(0xFFD1FAE5)
                                    : const Color(0xFFFEF3C7),
                                child: Text(
                                  initial,
                                  style: TextStyle(
                                    fontSize: 18,
                                    fontWeight: FontWeight.w800,
                                    color: live
                                        ? kPrimaryDark
                                        : const Color(0xFF92400E),
                                  ),
                                ),
                              ),
                              title: Text(name,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 16,
                                      color: kText)),
                              subtitle: Padding(
                                padding: const EdgeInsets.only(top: 3),
                                child: Text(
                                  live
                                      ? 'Tracking active'
                                      : 'Last seen ${timeAgoLabel(time)}',
                                  style: const TextStyle(
                                      color: kTextMuted, fontSize: 12),
                                ),
                              ),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 10, vertical: 5),
                                    decoration: BoxDecoration(
                                      color: live
                                          ? const Color(0xFFDCFCE7)
                                          : const Color(0xFFFEF3C7),
                                      borderRadius: BorderRadius.circular(20),
                                    ),
                                    child: Text(
                                      live ? 'LIVE' : timeAgoLabel(time),
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w800,
                                        color: live
                                            ? kPrimaryDark
                                            : const Color(0xFF92400E),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  const Icon(Icons.chevron_right,
                                      color: kTextMuted),
                                ],
                              ),
                              onTap: () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) =>
                                      DriverDetailPage(uid: d.id, name: name),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _MiniStat extends StatelessWidget {
  const _MiniStat({
    required this.label,
    required this.value,
    required this.color,
  });

  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 10),
      decoration: BoxDecoration(
        color: kCard,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        children: [
          Text(
            value,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w800,
              color: color,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            style: const TextStyle(fontSize: 11, color: kTextMuted),
          ),
        ],
      ),
    );
  }
}

class DriverDetailPage extends StatefulWidget {
  const DriverDetailPage({super.key, required this.uid, required this.name});
  final String uid;
  final String name;

  @override
  State<DriverDetailPage> createState() => _DriverDetailPageState();
}

class _DriverDetailPageState extends State<DriverDetailPage> {
  DateTime selectedDate = DateTime.now();
  bool isSatellite = false;

  String fmtTime(int? ms) {
    if (ms == null) return '--:--';
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    final h = d.hour.toString().padLeft(2, '0');
    final m = d.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  @override
  Widget build(BuildContext context) {
    final day = todayKey(selectedDate);
    final isToday = day == todayKey();
    final dayStream = db.doc('drivers/${widget.uid}/days/$day').snapshots();

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.name,
            style: const TextStyle(fontWeight: FontWeight.w800)),
      ),
      body: Column(
        children: [
          Container(
            margin: const EdgeInsets.fromLTRB(14, 12, 14, 10),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            decoration: BoxDecoration(
              color: kCard,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: const Color(0xFFE2E8F0)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                IconButton(
                  icon: const Icon(Icons.chevron_left),
                  onPressed: () => setState(() => selectedDate =
                      selectedDate.subtract(const Duration(days: 1))),
                ),
                Text(
                  prettyDate(selectedDate),
                  style: const TextStyle(
                      fontSize: 15, fontWeight: FontWeight.w700, color: kText),
                ),
                IconButton(
                  icon: const Icon(Icons.chevron_right),
                  onPressed: isToday
                      ? null
                      : () => setState(() => selectedDate =
                          selectedDate.add(const Duration(days: 1))),
                ),
              ],
            ),
          ),
          Expanded(
            child: StreamBuilder<DocumentSnapshot>(
              stream: dayStream,
              builder: (_, s) {
                if (s.hasError) {
                  return const Center(child: Text('Data nahi mila'));
                }
                if (!s.hasData) return const LoadingScreen();
                if (!s.data!.exists) {
                  return const Center(
                    child: Text(
                      'Is din koi route record nahi hai.',
                      style: TextStyle(color: kTextMuted, fontSize: 15),
                    ),
                  );
                }

                final data =
                    (s.data!.data() as Map<String, dynamic>?) ?? {};
                final rawPts = (data['points'] as List?) ?? [];
                final entries = <({LatLng pt, int? t})>[];

                for (final p in rawPts) {
                  final m = p as Map;
                  final lat = m['lat'];
                  final lng = m['lng'];
                  if (lat is! num || lng is! num) continue;
                  entries.add((
                    pt: LatLng(lat.toDouble(), lng.toDouble()),
                    t: (m['t'] as num?)?.toInt(),
                  ));
                }

                if (entries.isEmpty) {
                  return const Center(
                    child: Text(
                      'Is din koi route record nahi hai.',
                      style: TextStyle(color: kTextMuted, fontSize: 15),
                    ),
                  );
                }

                entries.sort((a, b) => (a.t ?? 0).compareTo(b.t ?? 0));
                final pts = entries.map((e) => e.pt).toList();
                final firstT = entries.first.t;
                final lastT = entries.last.t;

                double km = 0;
                for (var i = 1; i < pts.length; i++) {
                  final distM = Geolocator.distanceBetween(
                    pts[i - 1].latitude,
                    pts[i - 1].longitude,
                    pts[i].latitude,
                    pts[i].longitude,
                  );
                  if (distM < 5000) km += distM / 1000.0;
                }

                final hasMultiple = pts.length >= 2 &&
                    (pts.first.latitude != pts.last.latitude ||
                        pts.first.longitude != pts.last.longitude);

                return Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
                      child: Row(
                        children: [
                          Expanded(
                            child: _KpiCard(
                              label: 'Total Chala',
                              value: '${km.toStringAsFixed(2)} km',
                              icon: Icons.route,
                              highlight: true,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _KpiCard(
                              label: 'Samay',
                              value: '${fmtTime(firstT)} - ${fmtTime(lastT)}',
                              icon: Icons.schedule,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(20),
                          child: Stack(
                            children: [
                              FlutterMap(
                                key: ValueKey('$day-${pts.length}'),
                                options: hasMultiple
                                    ? MapOptions(
                                        initialCameraFit: CameraFit.bounds(
                                          bounds: LatLngBounds.fromPoints(pts),
                                          padding: const EdgeInsets.all(42),
                                        ),
                                      )
                                    : MapOptions(
                                        initialCenter: pts.last,
                                        initialZoom: 15,
                                      ),
                                children: [
                                  ...buildBaseTileLayers(isSatellite),
                                  if (pts.length >= 2)
                                    PolylineLayer(
                                      polylines: [
                                        Polyline(
                                          points: pts,
                                          strokeWidth: 5,
                                          color: isSatellite
                                              ? const Color(0xFF38BDF8)
                                              : const Color(0xFF1D4ED8),
                                        ),
                                      ],
                                    ),
                                  MarkerLayer(
                                    markers: [
                                      Marker(
                                        point: pts.first,
                                        width: 36,
                                        height: 36,
                                        child: Container(
                                          decoration: const BoxDecoration(
                                            color: kAccent,
                                            shape: BoxShape.circle,
                                            boxShadow: [
                                              BoxShadow(
                                                  color: Colors.black26,
                                                  blurRadius: 4)
                                            ],
                                          ),
                                          child: const Icon(Icons.flag,
                                              color: Colors.white, size: 20),
                                        ),
                                      ),
                                      Marker(
                                        point: pts.last,
                                        width: 38,
                                        height: 38,
                                        child: Container(
                                          decoration: const BoxDecoration(
                                            color: kDanger,
                                            shape: BoxShape.circle,
                                            boxShadow: [
                                              BoxShadow(
                                                  color: Colors.black26,
                                                  blurRadius: 4)
                                            ],
                                          ),
                                          child: const Icon(
                                              Icons.electric_rickshaw,
                                              color: Colors.white,
                                              size: 20),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                              Positioned(
                                top: 10,
                                right: 10,
                                child: _MapTypeToggle(
                                  isSatellite: isSatellite,
                                  onTap: () => setState(
                                      () => isSatellite = !isSatellite),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _KpiCard extends StatelessWidget {
  const _KpiCard({
    required this.label,
    required this.value,
    required this.icon,
    this.highlight = false,
  });

  final String label;
  final String value;
  final IconData icon;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: highlight ? kPrimary : kCard,
        borderRadius: BorderRadius.circular(18),
        border: highlight ? null : Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Row(
        children: [
          Icon(icon, color: highlight ? Colors.white70 : kPrimary, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 11,
                    color: highlight ? Colors.white70 : kTextMuted,
                  ),
                ),
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: highlight ? Colors.white : kText,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
