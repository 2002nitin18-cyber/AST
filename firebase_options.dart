import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

class DefaultFirebaseOptions {
  static FirebaseOptions get currentPlatform => kIsWeb ? web : android;

  static const web = FirebaseOptions(
    apiKey: 'AIzaSyCn7no0Wm05uFloOmjv5tdcwFWOYV49ICU',
    appId: '1:1014498275593:web:c5e576ea5d9fe2513663d8',
    messagingSenderId: '1014498275593',
    projectId: 'rickshaw-tracker-anc',
    authDomain: 'rickshaw-tracker-anc.firebaseapp.com',
  );

  static const android = FirebaseOptions(
    apiKey: 'AIzaSyB0HA22aZjEXHdl8LYNet0lGnglj37mgMs',
    appId: '1:1014498275593:android:17717fbd8d210e4e3663d8',
    messagingSenderId: '1014498275593',
    projectId: 'rickshaw-tracker-anc',
  );
}
