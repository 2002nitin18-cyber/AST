import 'dart:async';
import 'dart:ui';
import 'package:flutter/foundation.dart' show kIsWeb, defaultTargetPlatform, TargetPlatform;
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

bool get isAndroidApp => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

Future<void> initBackgroundService() async {
  if (!isAndroidApp) return;
  final service = FlutterBackgroundService();
  await service.configure(
    androidConfiguration: AndroidConfiguration(
      onStart: onStart,
      autoStart: false,
      autoStartOnBoot: true,
      isForegroundMode: true,
      initialNotificationTitle: 'Rickshaw Tracker chalu hai',
      initialNotificationContent: 'Location share ho rahi hai (band karne ke liye OFF dabao)',
      foregroundServiceTypes: [AndroidForegroundType.location],
    ),
    iosConfiguration: IosConfiguration(autoStart: false),
  );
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

  final doc = FirebaseFirestore.instance.doc('drivers/${user.uid}');
  final dn = user.displayName?.trim() ?? '';
  final driverName = dn.isNotEmpty ? dn : (user.email?.split('@').first ?? 'Driver');

  void savePos(Position pos) {
    doc.set({
      'name': driverName,
      'active': true,
      'lat': pos.latitude,
      'lng': pos.longitude,
      'time': FieldValue.serverTimestamp(),
    });
  }

  StreamSubscription<Position>? sub;

  service.on('stop').listen((_) async {
    await sub?.cancel();
    await doc.set({'active': false});
    await service.stopSelf();
  });

  try {
    final first = await Geolocator.getCurrentPosition(
      locationSettings: const LocationSettings(accuracy: LocationAccuracy.high),
    );
    savePos(first);
  } catch (_) {}

  sub = Geolocator.getPositionStream(
    locationSettings: const LocationSettings(
      accuracy: LocationAccuracy.high,
      distanceFilter: 10,
    ),
  ).listen(savePos, onError: (_) {});
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  await initBackgroundService();
  runApp(MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: ThemeData(colorSchemeSeed: const Color(0xFF0B6E4F)),
    home: StreamBuilder<User?>(
      stream: auth.authStateChanges(),
      builder: (_, s) {
        if (s.connectionState == ConnectionState.waiting) return const Loading();
        return s.data == null ? const Login() : RoleGate(s.data!);
      },
    ),
  ));
}

class Loading extends StatelessWidget {
  const Loading({super.key});
  @override
  Widget build(BuildContext c) =>
      const Scaffold(body: Center(child: CircularProgressIndicator()));
}

class Login extends StatefulWidget {
  const Login({super.key});
  @override
  State<Login> createState() => _LoginState();
}

class _LoginState extends State<Login> {
  final name = TextEditingController();
  final email = TextEditingController();
  final pass = TextEditingController();
  final code = TextEditingController();
  bool isSignup = false;
  bool busy = false;
  String error = '';

  Future<void> submit() async {
    setState(() { busy = true; error = ''; });
    try {
      if (isSignup) {
        if (name.text.trim().isEmpty) {
          setState(() { busy = false; error = 'Apna naam likho.'; });
          return;
        }
        if (code.text.trim().toLowerCase() != joinCode) {
          setState(() { busy = false; error = 'Join Code galat hai.'; });
          return;
        }
        final cred = await auth.createUserWithEmailAndPassword(
          email: email.text.trim(),
          password: pass.text,
        );
        await cred.user?.updateDisplayName(name.text.trim());
        await cred.user?.reload();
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
      if (mounted) setState(() => error = 'Internet check karke dobara koshish karo.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext c) => Scaffold(
        body: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(children: [
              Text(
                isSignup ? 'Naya Driver Account' : 'Login',
                style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 16),
              if (isSignup)
                TextField(
                  controller: name,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(labelText: 'Apna Naam'),
                ),
              TextField(
                controller: email,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(labelText: 'Email'),
              ),
              TextField(
                controller: pass,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Password (min 6 akshar)'),
              ),
              if (isSignup)
                TextField(
                  controller: code,
                  decoration: const InputDecoration(labelText: 'Join Code'),
                ),
              const SizedBox(height: 20),
              FilledButton(
                onPressed: busy ? null : submit,
                child: Text(isSignup ? 'Account Banao' : 'Login'),
              ),
              const SizedBox(height: 12),
              TextButton(
                onPressed: busy
                    ? null
                    : () => setState(() {
                          isSignup = !isSignup;
                          error = '';
                        }),
                child: Text(isSignup
                    ? 'Pehle se account hai? Login karo'
                    : 'Naya Driver? Account Banao'),
              ),
              if (error.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(error, style: const TextStyle(color: Colors.red)),
                ),
            ]),
          ),
        ),
      );
}

/// admins collection mein naam ho to map, warna driver screen.
class RoleGate extends StatefulWidget {
  const RoleGate(this.user, {super.key});
  final User user;
  @override
  State<RoleGate> createState() => _RoleGateState();
}

class _RoleGateState extends State<RoleGate> {
  late final role = db.doc('admins/${widget.user.uid}').get();
  @override
  Widget build(BuildContext c) => FutureBuilder(
        future: role,
        builder: (_, s) {
          if (s.hasError) {
            return const Scaffold(body: Center(child: Text('Internet check karke app dobara kholo')));
          }
          if (!s.hasData) return const Loading();
          return s.data!.exists ? const OwnerMap() : Driver(widget.user);
        },
      );
}

class Driver extends StatefulWidget {
  const Driver(this.user, {super.key});
  final User user;
  @override
  State<Driver> createState() => _DriverState();
}

class _DriverState extends State<Driver> {
  StreamSubscription<Position>? sub;
  bool on = false;
  bool busy = false;
  String message = '';
  late final doc = db.doc('drivers/${widget.user.uid}');

  String get driverName {
    final dn = auth.currentUser?.displayName?.trim() ?? widget.user.displayName?.trim() ?? '';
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
    setState(() { busy = true; message = ''; });
    var p = await Geolocator.checkPermission();
    if (p == LocationPermission.denied) p = await Geolocator.requestPermission();
    final gps = await Geolocator.isLocationServiceEnabled();
    if (!mounted) return;
    if (!gps || p == LocationPermission.denied || p == LocationPermission.deniedForever) {
      setState(() { busy = false; message = 'GPS on karo aur location allow karo'; });
      if (!gps) {
        await Geolocator.openLocationSettings();
      } else {
        await Geolocator.openAppSettings();
      }
      return;
    }

    if (isAndroidApp) {
      await FlutterBackgroundService().startService();
      if (mounted) setState(() { on = true; busy = false; });
      return;
    }

    sub = Geolocator.getPositionStream(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 10,
      ),
    ).listen(
      (pos) => doc.set({
        'name': driverName,
        'active': true,
        'lat': pos.latitude,
        'lng': pos.longitude,
        'time': FieldValue.serverTimestamp(),
      }),
      onError: (_) {
        stop();
        if (mounted) setState(() => message = 'Location band ho gayi. Dobara START dabao.');
      },
    );
    setState(() { on = true; busy = false; });
  }

  Future<void> stop() async {
    if (isAndroidApp) {
      FlutterBackgroundService().invoke('stop');
    } else {
      await sub?.cancel();
      sub = null;
      await doc.set({'active': false});
    }
    if (mounted) setState(() => on = false);
  }

  Future<void> confirmLogout() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Logout karein?'),
        content: const Text('Logout karne par dobara Email aur Password daalna padega.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Nahi')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Haan, Logout')),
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
    return Scaffold(
      body: Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          SizedBox.square(
            dimension: 220,
            child: FilledButton(
              style: FilledButton.styleFrom(
                  shape: const CircleBorder(),
                  backgroundColor: on ? Colors.red.shade700 : Colors.green.shade700),
              onPressed: busy ? null : (on ? stop : start),
              child: Text(on ? 'OFF' : 'START', style: const TextStyle(fontSize: 40)),
            ),
          ),
          const SizedBox(height: 20),
          Text(message.isNotEmpty ? message : (on ? 'Location share ho rahi hai' : 'Location band hai')),
          const SizedBox(height: 24),
          Text(driverName, style: const TextStyle(color: Colors.grey, fontSize: 13)),
          TextButton(onPressed: confirmLogout, child: const Text('Logout')),
        ]),
      ),
    );
  }
}

class OwnerMap extends StatefulWidget {
  const OwnerMap({super.key});
  @override
  State<OwnerMap> createState() => _OwnerMapState();
}

class _OwnerMapState extends State<OwnerMap> {
  final drivers = db.collection('drivers').where('active', isEqualTo: true).snapshots();

  String ago(Timestamp? t) {
    if (t == null) return 'abhi';
    final m = DateTime.now().difference(t.toDate()).inMinutes;
    return m < 1 ? 'abhi' : '$m min pehle';
  }

  @override
  Widget build(BuildContext c) => Scaffold(
        appBar: AppBar(
          title: const Text('Mere Drivers'),
          actions: [
            IconButton(icon: const Icon(Icons.logout), onPressed: () => auth.signOut()),
          ],
        ),
        body: StreamBuilder(
          stream: drivers,
          builder: (_, s) {
            if (s.hasError) return const Center(child: Text('Data nahi mila'));
            final docs = s.data?.docs ?? [];
            return FlutterMap(
              options: const MapOptions(initialCenter: LatLng(22.97, 78.65), initialZoom: 5),
              children: [
                TileLayer(
                  urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                  userAgentPackageName: 'com.example.rickshaw',
                ),
                MarkerLayer(markers: [
                  for (final d in docs)
                    Marker(
                      point: LatLng(d['lat'], d['lng']),
                      width: 130,
                      height: 90,
                      child: Column(children: [
                        Container(
                          color: Colors.white,
                          child: Text('${d['name']}\n${ago(d['time'])}',
                              textAlign: TextAlign.center,
                              style: const TextStyle(color: Colors.black, fontSize: 11)),
                        ),
                        const Icon(Icons.electric_rickshaw, size: 34, color: Colors.green),
                      ]),
                    ),
                ]),
                const SimpleAttributionWidget(source: Text('OpenStreetMap contributors')),
              ],
            );
          },
        ),
      );
}
