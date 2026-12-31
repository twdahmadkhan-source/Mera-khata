import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:image_picker/image_picker.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart'; 
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart' show ConflictAlgorithm;
import 'package:url_launcher/url_launcher.dart';
import 'db.dart';
import 'main.dart';  

const green = Color(0xFF1B5E20), red = Color(0xFFB71C1C), blue = Color(0xFF1565C0);
final guest = ValueNotifier<bool>(false);
final isPro = ValueNotifier<bool>(false);
final adFreeUntil = ValueNotifier<int>(0);

class Svc {
  static final _tts = FlutterTts();
  static InterstitialAd? _ad;
  static RewardedAd? _rewardAd;
  static StreamSubscription<List<PurchaseDetails>>? _sub;

  // ======== ADMOB AD UNIT IDS ========
  static const String adUnitId = 'ca-app-pub-6419260533832206/3534821130';
  static const String bannerUnitId = 'ca-app-pub-3940256099942544/6300978111';
  static const String rewardedUnitId = 'ca-app-pub-3940256099942544/5224354917';
  static const String proProductId = 'mera_khata_pro_monthly';

  static bool get isAdFree => isPro.value || DateTime.now().millisecondsSinceEpoch < adFreeUntil.value;
  static User? get user => firebaseReady ? FirebaseAuth.instance.currentUser : null;

  static Future<void> initMonetization() async {
    final prefs = await SharedPreferences.getInstance();
    isPro.value = prefs.getBool('is_pro') ?? false;
    adFreeUntil.value = prefs.getInt('ad_free_until') ?? 0;
    try {
      await MobileAds.instance.initialize();
      loadAd();
      loadRewardedAd();
    } catch (_) {}
    try {
      _sub?.cancel();
      _sub = InAppPurchase.instance.purchaseStream.listen((list) async {
        for (final pur in list) {
          if (pur.status == PurchaseStatus.purchased || pur.status == PurchaseStatus.restored) {
            isPro.value = true;
            await prefs.setBool('is_pro', true);
          }
          if (pur.pendingCompletePurchase) {
            await InAppPurchase.instance.completePurchase(pur);
          }
        }
      });
    } catch (_) {}
  }

  static void loadAd() {
    if (isAdFree) return;
    InterstitialAd.load(
      adUnitId: adUnitId,
      request: const AdRequest(),
      adLoadCallback: InterstitialAdLoadCallback(
        onAdLoaded: (ad) => _ad = ad,
        onAdFailedToLoad: (_) => _ad = null,
      ),
    );
  }

  static void loadRewardedAd() {
    if (isPro.value) return;
    RewardedAd.load(
      adUnitId: rewardedUnitId,
      request: const AdRequest(),
      rewardedAdLoadCallback: RewardedAdLoadCallback(
        onAdLoaded: (ad) => _rewardAd = ad,
        onAdFailedToLoad: (_) => _rewardAd = null,
      ),
    );
  }

  static Future<void> showDailyAd() async {
    if (isAdFree) return;
    final prefs = await SharedPreferences.getInstance();
    final today = DateFormat('yyyy-MM-dd').format(DateTime.now());
    final savedDay = prefs.getString('ad_day') ?? '';
    int count = savedDay == today ? (prefs.getInt('ad_count') ?? 0) : 0;

    if (count >= 2) return;

    if (_ad != null) {
      await prefs.setString('ad_day', today);
      await prefs.setInt('ad_count', count + 1);
      final currentAd = _ad;
      _ad = null;
      currentAd?.fullScreenContentCallback = FullScreenContentCallback(
        onAdDismissedFullScreenContent: (ad) {
          ad.dispose();
          loadAd();
        },
        onAdFailedToShowFullScreenContent: (ad, _) {
          ad.dispose();
          loadAd();
        },
      );
      await currentAd?.show();
    } else {
      loadAd();
    }
  }

  static Future<String> watchRewardedFor6Hours() async {
    if (_rewardAd == null) {
      loadRewardedAd();
      return 'Video ad load ho raha hai, 5 second baad dobara tap karein';
    }
    final completer = Completer<String>();
    bool rewarded = false;
    final ad = _rewardAd!;
    _rewardAd = null;
    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdDismissedFullScreenContent: (a) {
        a.dispose();
        loadRewardedAd();
        if (!completer.isCompleted) {
          completer.complete(rewarded
            ? 'Mubarak ho! Ab 6 ghante tak koi ad nahi dikhega'
            : 'Poori video dekhein taake 6 ghante ad-free mil sake');
        }
      },
      onAdFailedToShowFullScreenContent: (a, _) {
        a.dispose();
        loadRewardedAd();
        if (!completer.isCompleted) {
          completer.complete('Video nahi chal saki, dobara koshish karein');
        }
      },
    );
    await ad.show(onUserEarnedReward: (_, __) async {
      rewarded = true;
      final until = DateTime.now().add(const Duration(hours: 6)).millisecondsSinceEpoch;
      adFreeUntil.value = until;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt('ad_free_until', until);
    });
    return completer.future;
  }

  static Future<String> buyPro() async {
    try {
      final ok = await InAppPurchase.instance.isAvailable();
      if (!ok) return 'Google Play Billing abhi available nahi hai';
      final res = await InAppPurchase.instance.queryProductDetails({proProductId});
      if (res.productDetails.isEmpty) {
        return 'Play Console par $proProductId (Rs 350/month) plan set karein';
      }
      final param = PurchaseParam(productDetails: res.productDetails.first);
      await InAppPurchase.instance.buyNonConsumable(purchaseParam: param);
      return 'Payment window khul rahi hai...';
    } catch (_) {
      return 'Payment shuru nahi ho saki. Internet check karein.';
    }
  }

  static Future<void> speak(String t) async {
    try {
      await _tts.setLanguage('ur-PK');
      await _tts.speak(t);
    } catch (_) {}
  }

  static Future<String?> savePhoto(XFile f) async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      final path = p.join(dir.path, 'ph_${DateTime.now().millisecondsSinceEpoch}.jpg');
      await f.saveTo(path);
      return path;
    } catch (_) {
      return null;
    }
  }

  static String _num(String phone) {
    var d = phone.replaceAll(RegExp(r'\D'), '');
    if (d.startsWith('0')) d = '92${d.substring(1)}';
    return d;
  }

  static Future<void> call(String phone) => launchUrl(Uri.parse('tel:$phone'));

  static Future<void> whatsapp(String phone, String name, double bal) => launchUrl(
    Uri.parse('whatsapp://send?phone=${_num(phone)}&text=${Uri.encodeComponent('Salam $name bhai, aapke ${bal.abs().toStringAsFixed(0)} rupay baqi hain. Shukriya.')}'),
    mode: LaunchMode.externalApplication);

  static Future<String> backup() async {
    if (!firebaseReady) return 'Cloud Backup jald active hoga (Firebase setup baqi hai)';
    final u = user;
    if (u == null) return 'Backup ke liye Google se login karein';
    final d = await DB.db;
    final root = FirebaseFirestore.instance.collection('users').doc(u.uid);
    var batch = FirebaseFirestore.instance.batch();
    var n = 0;
    for (final c in await d.query('customers')) {
      final es = await d.query('entries', where: 'customer_id=?', whereArgs: [c['id']]);
      batch.set(root.collection('customers').doc('${c['id']}'), {...c, 'photo': null, 'entries': es});
      if (++n % 100 == 0) {
        await batch.commit();
        batch = FirebaseFirestore.instance.batch();
      }
    }
    await batch.commit();
    await root.set({'last_backup': FieldValue.serverTimestamp(), 'email': u.email}, SetOptions(merge: true));
    (await SharedPreferences.getInstance()).setInt('last_backup', DateTime.now().millisecondsSinceEpoch);
    return 'Backup ho gaya ✔';
  }

  static Future<void> autoBackup() async {
    if (!firebaseReady || user == null) return;
    final last = (await SharedPreferences.getInstance()).getInt('last_backup') ?? 0;
    if (DateTime.now().millisecondsSinceEpoch - last > 20 * 3600 * 1000) {
      try {
        await backup();
      } catch (_) {}
    }
  }

  static Future<String> restoreBackup() async {
    if (!firebaseReady) return 'Cloud Backup abhi setup nahi hua';
    final u = user;
    if (u == null) return 'Pehle Google se login karein';
    final snap = await FirebaseFirestore.instance.collection('users').doc(u.uid).collection('customers').get();
    if (snap.docs.isEmpty) return 'Koi backup nahi mila';
    final d = await DB.db;
    await d.transaction((t) async {
      for (final doc in snap.docs) {
        final m = doc.data();
        final es = List<Map<String, dynamic>>.from((m['entries'] ?? []).map((e) => Map<String, dynamic>.from(e)));
        m.remove('entries');
        await t.insert('customers', m, conflictAlgorithm: ConflictAlgorithm.replace);
        await t.delete('entries', where: 'customer_id=?', whereArgs: [m['id']]);
        for (final e in es) {
          await t.insert('entries', e, conflictAlgorithm: ConflictAlgorithm.replace);
        }
      }
    });
    DB.bump();
    return 'Khata wapis aa gaya ✔';
  }

  static Future<DateTime?> lastBackup() async {
    final v = (await SharedPreferences.getInstance()).getInt('last_backup');
    return v == null ? null : DateTime.fromMillisecondsSinceEpoch(v);
  }

  static Future<void> pdf([int? id]) async {
    final all = await DB.customers();
    final list = id == null ? all : all.where((c) => c['id'] == id).toList();
    final df = DateFormat('dd-MM-yyyy');
    final bold = pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold);
    final w = <pw.Widget>[
      pw.Text('Mera Khata - ${df.format(DateTime.now())}', style: pw.TextStyle(fontSize: 22, fontWeight: pw.FontWeight.bold)),
      pw.SizedBox(height: 12),
import 'dart:io';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'db.dart';
import 'main.dart';
import 'screens2.dart';
import 'svc.dart';

String rs(num n) => 'Rs ${NumberFormat('#,##0.##').format(n)}';
double bal(M c) => (c['balance'] as num).toDouble();
void snack(BuildContext c, String m) =>
  ScaffoldMessenger.of(c).showSnackBar(SnackBar(content: Text(m, style: const TextStyle(fontSize: 20))));

Future<bool> confirm(BuildContext c, String msg) async =>
  await showDialog<bool>(
    context: c,
    builder: (d) => AlertDialog(
      title: Text(msg, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Nahi / نہیں', style: TextStyle(fontSize: 22))),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: red),
          onPressed: () => Navigator.pop(d, true),
          child: const Text('Haan / ہاں', style: TextStyle(fontSize: 22))),
      ],
    )) ??
  false;

Widget avatar(M c, double r) {
  final p = c['photo'] as String?;
  final ok = p != null && File(p).existsSync();
  return CircleAvatar(
    radius: r,
    backgroundColor: Colors.grey.shade300,
    backgroundImage: ok ? FileImage(File(p)) : null,
    child: ok ? null : Icon(Icons.person, size: r, color: Colors.grey.shade600));
}

class BigBtn extends StatelessWidget {
  final Color color;
  final IconData icon;
  final String urdu, roman;
  final VoidCallback? onTap;
  const BigBtn(this.color, this.icon, this.urdu, this.roman, this.onTap, {super.key});
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: SizedBox(
      height: 112,
      width: double.infinity,
      child: ElevatedButton(
        style: ElevatedButton.styleFrom(
          backgroundColor: color, foregroundColor: Colors.white, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18))),
        onPressed: onTap,
        child: Row(children: [
          Icon(icon, size: 50),
          const SizedBox(width: 16),
          Expanded(
            child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(urdu, style: const TextStyle(fontSize: 26, fontWeight: FontWeight.bold)),
              Text(roman, style: const TextStyle(fontSize: 18)),
            ])),
        ]),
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
  bool busy = false;
  Future<void> google() async {
    if (!firebaseReady) {
      snack(context, 'Google Login abhi tayyar ho raha hai. Abhi Bina Login Chalao dabayein.');
      return;
    }
    setState(() => busy = true);
    try {
      final g = await GoogleSignIn().signIn();
      if (g == null) return;
      final a = await g.authentication;
      await FirebaseAuth.instance.signInWithCredential(GoogleAuthProvider.credential(accessToken: a.accessToken, idToken: a.idToken));
      (await SharedPreferences.getInstance()).setBool('logged_in', true);
    } catch (e) {
      if (mounted) snack(context, 'Login nahi ho saka. Internet check karein.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          const Icon(Icons.menu_book, size: 110, color: green),
          const SizedBox(height: 12),
          const Text('Mera Khata', style: TextStyle(fontSize: 38, fontWeight: FontWeight.bold, color: green)),
          const Text('محفوظ ادھار کھاتہ', style: TextStyle(fontSize: 28)),
          const SizedBox(height: 40),
          BigBtn(blue, Icons.login, 'گوگل سے لاگ ان کریں', 'Google Se Login Karein', busy ? () {} : google),
          BigBtn(Colors.grey.shade700, Icons.person_outline, 'بغیر لاگ ان کے چلائیں', 'Bina Login Ke Chalao', () async {
            (await SharedPreferences.getInstance()).setBool('guest', true);
            guest.value = true;
          }),
          if (busy) const Padding(padding: EdgeInsets.all(16), child: CircularProgressIndicator()),
          const SizedBox(height: 16),
          const Text('Ek baar login karein, hamesha login rahenge.', textAlign: TextAlign.center, style: TextStyle(fontSize: 18)),
        ]),
      ),
    ),
  );
}

class Shell extends StatefulWidget {
  const Shell({super.key});
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> with WidgetsBindingObserver {
  int i = 0;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Svc.autoBackup();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.paused || s == AppLifecycleState.resumed) Svc.autoBackup();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: IndexedStack(index: i, children: const [HomePage(), CustomerList(), BackupPage(), SettingsPage()]),
    bottomNavigationBar: NavigationBar(
      height: 76,
      selectedIndex: i,
      onDestinationSelected: (v) => setState(() => i = v),
      destinations: const [
        NavigationDestination(icon: Icon(Icons.home, size: 30), label: 'Home'),
        NavigationDestination(icon: Icon(Icons.people, size: 30), label: 'Sab Khate'),
        NavigationDestination(icon: Icon(Icons.cloud_upload, size: 30), label: 'Backup'),
        NavigationDestination(icon: Icon(Icons.settings, size: 30), label: 'Settings'),
      ],
    ),
  );
}

class HomePage extends StatelessWidget {
  const HomePage({super.key});

  Future<void> _flow(BuildContext c, String type) async {
    final cust = await Navigator.push<M>(c, MaterialPageRoute(builder: (_) => const CustomerList(pick: true)));
    if (cust != null && c.mounted) Navigator.push(c, MaterialPageRoute(builder: (_) => AddEntryPage(cust, type)));
  }

  Widget _total(String urdu, String roman, double v, Color col) => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(color: col.withOpacity(.1), border: Border.all(color: col, width: 2), borderRadius: BorderRadius.circular(16)),
    child: Column(children: [
      Text(urdu, style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: col)),
      Text(roman, style: const TextStyle(fontSize: 14, color: col)),
      const SizedBox(height: 6),
      FittedBox(child: Text(rs(v), style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold, color: col))),
    ]),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Mera Khata • میرا کھاتہ')),
    bottomNavigationBar: const AdBannerBox(),
    body: ValueListenableBuilder<int>(
      valueListenable: DB.tick,
      builder: (_, __, ___) => FutureBuilder<List<M>>(
        future: DB.customers(),
        builder: (c, s) {
          double lena = 0, dena = 0;
          for (final x in s.data ?? <M>[]) {
            final b = bal(x);
            b > 0 ? lena += b : dena -= b;
          }
          return ListView(padding: const EdgeInsets.all(16), children: [
            Row(children: [
              Expanded(child: _total('کتنا لینا ہے', 'Kitna Lena Hai', lena, green)),
              const SizedBox(width: 12),
              Expanded(child: _total('کتنا دینا ہے', 'Kitna Dena Hai', dena, red)),
            ]),
            const SizedBox(height: 16),
            BigBtn(green, Icons.add_circle, 'پیسے ملے / واپس آئے', 'Paisa Mila / Wapis Aaya', () => _flow(c, 'received')),
            BigBtn(red, Icons.remove_circle, 'ادھار دیا', 'Udhar Diya', () => _flow(c, 'given')),
            BigBtn(blue, Icons.person_add, 'نیا کھاتہ بناؤ', 'Naya Khata Banao / Naya Banda Add Karo',
              () => Navigator.push(c, MaterialPageRoute(builder: (_) => const AddCustomerPage()))),
            ValueListenableBuilder<bool>(
              valueListenable: isPro,
              builder: (_, pro, __) => ValueListenableBuilder<int>(
                valueListenable: adFreeUntil,
                builder: (_, until, __) {
                  if (pro) return const SizedBox.shrink();
                  final rem = until - DateTime.now().millisecondsSinceEpoch;
                  if (rem > 0) {
                    final hrs = (rem / 3600000).ceil();
                    return Card(
                      color: Colors.green.shade50,
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Text('Ad-Free Active: Taqreeban $hrs ghante baqi hain ✔',
                          textAlign: TextAlign.center, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: green)),
                      ),
                    );
                  }
                  return BigBtn(Colors.deepOrange, Icons.ondemand_video, '6 گھنٹے ایڈ فری چلائیں', '1 Video Ad Dekhein -> 6 Ghante No Ads', () async {
                    final msg = await Svc.watchRewardedFor6Hours();
                    if (c.mounted) snack(c, msg);
                  });
                },
              ),
            ),
          ]);
        },
      ),
    ),
  );
}
