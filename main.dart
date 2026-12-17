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
const kBg = Color(0xFFF3F6F4);
const kCard = Colors.white;
const kTextMuted = Color(0xFF64748B);
const kDanger = Color(0xFFC62828);

bool get isAndroidApp =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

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
  if (todayKey(d) == todayKey(now)) return 'Aaj, ${d.day} ${months[d.month - 1]}';
  return '${d.day} ${months[d.month - 1]} ${d.year}';
}

Future<void> initBackgroundService() async {
  if (!isAndroidApp) return;
  try {
    final service = FlutterBackgroundService();
    await service.configure(
      androidConfiguration: AndroidConfiguration(
        onStart: onStart,
        autoStart: false,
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

  final fdb = FirebaseFirestore.instance;
  final doc = fdb.doc('drivers/${user.uid}');
  final dn = user.displayName?.trim() ?? '';
  final driverName =
      dn.isNotEmpty ? dn : (user.email?.split('@').first ?? 'Driver');

  String currentDay = todayKey();
  double totalKm = 0;
  double? lastLat;
  double? lastLng;
  DateTime? lastDocWrite;

  Future<void> loadDay(String day) async {
    currentDay = day;
    totalKm = 0;
    lastLat = null;
    lastLng = null;
    try {
      final snap = await doc.collection('days').doc(day).get();
      if (snap.exists) {
        final data = snap.data() ?? {};
        totalKm = ((data['km'] ?? 0) as num).toDouble();
        final pts = (data['points'] as List?) ?? [];
        if (pts.isNotEmpty) {
          final last = pts.last as Map;
          lastLat = (last['lat'] as num).toDouble();
          lastLng = (last['lng'] as num).toDouble();
        }
      }
    } catch (_) {}
  }

  await loadDay(currentDay);

  Future<void> savePos(Position pos) async {
    final now = DateTime.now();
    final day = todayKey(now);
    if (day != currentDay) await loadDay(day);

    // Throttle live doc writes to avoid unnecessary network lag.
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
      if (lastLat != null && distM < 5000) {
        totalKm += distM / 1000.0;
      }
      lastLat = pos.latitude;
      lastLng = pos.longitude;
      await doc.collection('days').doc(day).set({
        'name': driverName,
        'date': day,
        'km': totalKm,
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
    // Do not block the first UI frame on background service setup.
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
                width: 68,
                height: 68,
                decoration: BoxDecoration(
                  color: kPrimary,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: const Icon(Icons.electric_rickshaw,
                    color: Colors.white, size: 36),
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
              stops: [0.0, 0.34, 0.34, 1.0],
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
                        width: 72,
                        height: 72,
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(22),
                          boxShadow: const [
                            BoxShadow(
                              color: Colors.black26,
                              blurRadius: 16,
                              offset: Offset(0, 6),
                            )
                          ],
                        ),
                        child: const Icon(Icons.electric_rickshaw,
                            size: 40, color: kPrimary),
                      ),
                      const SizedBox(height: 14),
                      const Text(
                        'Rickshaw Tracker',
                        style: TextStyle(
                          fontSize: 26,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                          letterSpacing: 0.3,
                        ),
                      ),
                      const SizedBox(height: 4),
                      const Text(
                        'Live Tracking & Daily Route Summary',
                        style: TextStyle(fontSize: 13, color: Colors.white70),
                      ),
                      const SizedBox(height: 26),
                      Container(
                        padding: const EdgeInsets.all(22),
                        decoration: BoxDecoration(
                          color: kCard,
                          borderRadius: BorderRadius.circular(24),
                          boxShadow: const [
                            BoxShadow(
                              color: Color(0x14000000),
                              blurRadius: 24,
                              offset: Offset(0, 8),
                            )
                          ],
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              isSignup ? 'Naya Driver Account' : 'Welcome Back',
                              style: const TextStyle(
                                fontSize: 20,
                                fontWeight: FontWeight.w700,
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
                            const SizedBox(height: 20),
                            SizedBox(
                              height: 50,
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
                                    fontWeight: FontWeight.w600),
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
    _checkRunning();
  }

  Future<void> _checkRunning() async {
    if (!isAndroidApp) return;
    final running = await FlutterBackgroundService().isRunning();
    if (mounted) setState(() => on = running);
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
          setState(() => message = 'Location band ho gayi. Dobara START dabao.');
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
        on ? const Color(0x33C62828) : const Color(0x330A6B4B);
    final todayStream =
        db.doc('drivers/${widget.user.uid}/days/${todayKey()}').snapshots();

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(driverName,
                style:
                    const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            const Text('Driver Dashboard',
                style: TextStyle(fontSize: 12, color: Colors.white70)),
          ],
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
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            children: [
              // Status pill
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                decoration: BoxDecoration(
                  color: on
                      ? const Color(0xFFE8F5E9)
                      : const Color(0xFFF1F5F9),
                  borderRadius: BorderRadius.circular(30),
                  border: Border.all(
                    color: on
                        ? const Color(0xFF4CAF50)
                        : const Color(0xFFCBD5E1),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: on ? Colors.green : Colors.grey,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      on ? 'DUTY CHALU HAI' : 'DUTY BAND HAI',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                        color: on ? kPrimaryDark : kTextMuted,
                        letterSpacing: 0.5,
                      ),
                    ),
                  ],
                ),
              ),
              const Spacer(),
              // Big tactile button
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: ringColor,
                ),
                child: SizedBox.square(
                  dimension: 210,
                  child: FilledButton(
                    style: FilledButton.styleFrom(
                      shape: const CircleBorder(),
                      backgroundColor: btnColor,
                      elevation: 6,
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
                                  size: 56),
                              const SizedBox(height: 4),
                              Text(
                                on ? 'OFF' : 'START',
                                style: const TextStyle(
                                  fontSize: 34,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 1,
                                ),
                              ),
                            ],
                          ),
                  ),
                ),
              ),
              const SizedBox(height: 20),
              Text(
                message.isNotEmpty
                    ? message
                    : (on
                        ? 'Location background mein share ho rahi hai'
                        : 'Kaam shuru karne ke liye START dabao'),
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 15,
                  color: message.isNotEmpty ? kDanger : kTextMuted,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const Spacer(),
              // Today summary card
              StreamBuilder<DocumentSnapshot>(
                stream: todayStream,
                builder: (_, s) {
                  double km = 0;
                  if (s.hasData && s.data!.exists) {
                    final d = s.data!.data() as Map<String, dynamic>?;
                    km = ((d?['km'] ?? 0) as num).toDouble();
                  }
                  return Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                      color: kCard,
                      borderRadius: BorderRadius.circular(20),
                      boxShadow: const [
                        BoxShadow(
                          color: Color(0x0D000000),
                          blurRadius: 12,
                          offset: Offset(0, 4),
                        )
                      ],
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 48,
                          height: 48,
                          decoration: BoxDecoration(
                            color: const Color(0xFFE8F5E9),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: const Icon(Icons.route, color: kPrimary),
                        ),
                        const SizedBox(width: 14),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('Aaj ka Total',
                                style:
                                    TextStyle(color: kTextMuted, fontSize: 13)),
                            Text(
                              '${km.toStringAsFixed(2)} km',
                              style: const TextStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.w800,
                                color: kPrimaryDark,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  );
                },
              ),
            ],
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
        indicatorColor: const Color(0xFFD7EFE5),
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

class OwnerMapTab extends StatefulWidget {
  const OwnerMapTab({super.key});
  @override
  State<OwnerMapTab> createState() => _OwnerMapTabState();
}

class _OwnerMapTabState extends State<OwnerMapTab> {
  final mapController = MapController();
  late final Stream<QuerySnapshot> driversStream =
      db.collection('drivers').where('active', isEqualTo: true).snapshots();

  String ago(Timestamp? t) {
    if (t == null) return 'abhi';
    final m = DateTime.now().difference(t.toDate()).inMinutes;
    if (m < 1) return 'abhi';
    if (m < 60) return '$m min';
    return '${(m / 60).floor()}h';
  }

  void openDetail(String uid, String name) {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => DriverDetailPage(uid: uid, name: name)),
    );
  }

  @override
  Widget build(BuildContext c) => Scaffold(
        appBar: AppBar(
          title: const Text('Live Fleet Map',
              style: TextStyle(fontWeight: FontWeight.w700)),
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
            final points = <LatLng>[];
            final markers = <Marker>[];

            for (final d in docs) {
              final data = d.data() as Map<String, dynamic>;
              final lat = data['lat'];
              final lng = data['lng'];
              if (lat is! num || lng is! num) continue;
              final pt = LatLng(lat.toDouble(), lng.toDouble());
              points.add(pt);
              final name = (data['name'] ?? 'Driver').toString();
              final time = data['time'] as Timestamp?;
              markers.add(
                Marker(
                  point: pt,
                  width: 140,
                  height: 76,
                  child: GestureDetector(
                    onTap: () => openDetail(d.id, name),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(10),
                            boxShadow: const [
                              BoxShadow(
                                  color: Colors.black26,
                                  blurRadius: 6,
                                  offset: Offset(0, 2))
                            ],
                          ),
                          child: Text(
                            '$name · ${ago(time)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.black87,
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Container(
                          padding: const EdgeInsets.all(5),
                          decoration: const BoxDecoration(
                            color: kPrimary,
                            shape: BoxShape.circle,
                            boxShadow: [
                              BoxShadow(color: Colors.black26, blurRadius: 4)
                            ],
                          ),
                          child: const Icon(Icons.electric_rickshaw,
                              size: 20, color: Colors.white),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }

            return Stack(
              children: [
                FlutterMap(
                  mapController: mapController,
                  options: const MapOptions(
                    initialCenter: LatLng(28.7041, 77.1025),
                    initialZoom: 11,
                  ),
                  children: [
                    TileLayer(
                      urlTemplate:
                          'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                      userAgentPackageName: 'com.example.rickshaw',
                    ),
                    MarkerLayer(markers: markers),
                    const SimpleAttributionWidget(
                        source: Text('OpenStreetMap contributors')),
                  ],
                ),
                // Top active pill
                Positioned(
                  top: 12,
                  left: 12,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 8),
                    decoration: BoxDecoration(
                      color: kCard,
                      borderRadius: BorderRadius.circular(24),
                      boxShadow: const [
                        BoxShadow(color: Colors.black12, blurRadius: 10)
                      ],
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 9,
                          height: 9,
                          decoration: BoxDecoration(
                            color: docs.isNotEmpty ? Colors.green : Colors.grey,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          docs.isNotEmpty
                              ? '${docs.length} Driver Live'
                              : 'Koi driver live nahi hai',
                          style: const TextStyle(
                              fontWeight: FontWeight.w700, fontSize: 13),
                        ),
                      ],
                    ),
                  ),
                ),
                // Center on active drivers button
                if (points.isNotEmpty)
                  Positioned(
                    right: 14,
                    bottom: 24,
                    child: FloatingActionButton.small(
                      backgroundColor: kCard,
                      foregroundColor: kPrimary,
                      onPressed: () {
                        if (points.length == 1) {
                          mapController.move(points.first, 15);
                        } else {
                          mapController.fitCamera(
                            CameraFit.bounds(
                              bounds: LatLngBounds.fromPoints(points),
                              padding: const EdgeInsets.all(60),
                            ),
                          );
                        }
                      },
                      child: const Icon(Icons.my_location),
                    ),
                  ),
              ],
            );
          },
        ),
      );
}

class DriversListTab extends StatelessWidget {
  const DriversListTab({super.key});

  String lastSeen(Timestamp? t) {
    if (t == null) return 'Abhi tak start nahi hua';
    final d = t.toDate();
    final diff = DateTime.now().difference(d);
    if (diff.inMinutes < 1) return 'Abhi update hua';
    if (diff.inMinutes < 60) return '${diff.inMinutes} min pehle';
    if (diff.inHours < 24) return '${diff.inHours} ghante pehle';
    return '${d.day}/${d.month}/${d.year}';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Sabhi Drivers',
            style: TextStyle(fontWeight: FontWeight.w700)),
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

          return ListView.builder(
            padding: const EdgeInsets.all(14),
            itemCount: docs.length,
            itemBuilder: (_, i) {
              final d = docs[i];
              final data = d.data() as Map<String, dynamic>;
              final name = (data['name'] ?? 'Driver').toString();
              final active = data['active'] == true;
              final time = data['time'] as Timestamp?;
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
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  leading: CircleAvatar(
                    radius: 24,
                    backgroundColor: active
                        ? const Color(0xFFD7EFE5)
                        : const Color(0xFFE2E8F0),
                    child: Text(
                      initial,
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        color: active ? kPrimary : kTextMuted,
                      ),
                    ),
                  ),
                  title: Text(name,
                      style: const TextStyle(
                          fontWeight: FontWeight.w700, fontSize: 16)),
                  subtitle: Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      lastSeen(time),
                      style: const TextStyle(color: kTextMuted, fontSize: 12),
                    ),
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: active
                              ? const Color(0xFFE8F5E9)
                              : const Color(0xFFF1F5F9),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          active ? 'LIVE' : 'OFF',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                            color: active ? kPrimary : kTextMuted,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      const Icon(Icons.chevron_right, color: kTextMuted),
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
          );
        },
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
            style: const TextStyle(fontWeight: FontWeight.w700)),
      ),
      body: Column(
        children: [
          // Date switcher pill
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
                      fontSize: 15, fontWeight: FontWeight.w700),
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
                final km = ((data['km'] ?? 0) as num).toDouble();
                final rawPts = (data['points'] as List?) ?? [];
                final pts = <LatLng>[];
                int? firstT;
                int? lastT;

                for (final p in rawPts) {
                  final m = p as Map;
                  final lat = m['lat'];
                  final lng = m['lng'];
                  if (lat is! num || lng is! num) continue;
                  pts.add(LatLng(lat.toDouble(), lng.toDouble()));
                  firstT ??= (m['t'] as num?)?.toInt();
                  lastT = (m['t'] as num?)?.toInt();
                }

                if (pts.isEmpty) {
                  return const Center(
                    child: Text(
                      'Is din koi route record nahi hai.',
                      style: TextStyle(color: kTextMuted, fontSize: 15),
                    ),
                  );
                }

                final hasMultiple = pts.length >= 2 &&
                    (pts.first.latitude != pts.last.latitude ||
                        pts.first.longitude != pts.last.longitude);

                return Column(
                  children: [
                    // Summary KPI row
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
                    // Route map
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(20),
                          child: FlutterMap(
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
                              TileLayer(
                                urlTemplate:
                                    'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                                userAgentPackageName: 'com.example.rickshaw',
                              ),
                              if (pts.length >= 2)
                                PolylineLayer(
                                  polylines: [
                                    Polyline(
                                      points: pts,
                                      strokeWidth: 5,
                                      color: const Color(0xFF1565C0),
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
                                        color: Colors.green,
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
                    color: highlight ? Colors.white : Colors.black87,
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
