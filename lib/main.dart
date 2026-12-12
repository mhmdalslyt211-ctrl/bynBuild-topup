import 'dart:async';
import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:image_picker/image_picker.dart';
import 'package:url_launcher/url_launcher.dart';
import 'firebase_config.dart';

typedef M = Map<String, dynamic>;
typedef QS = QuerySnapshot<M>;
typedef DS = DocumentSnapshot<M>;
typedef QD = QueryDocumentSnapshot<M>;

final db = FirebaseFirestore.instance;
final auth = FirebaseAuth.instance;
const cur = r'$';

const stLabel = {
  'pending': 'قيد الانتظار',
  'processing': 'قيد التنفيذ',
  'done': 'مكتمل',
  'approved': 'مقبول',
  'rejected': 'مرفوض',
};
const ledgerLabel = {
  'deposit': 'إيداع',
  'purchase': 'شراء',
  'refund': 'استرجاع',
  'admin_add': 'إضافة إدارية',
  'admin_deduct': 'خصم إداري',
};

Color stColor(String s) =>
    {
      'pending': Colors.orange,
      'processing': Colors.blue,
      'done': Colors.green,
      'approved': Colors.green,
      'rejected': Colors.red,
    }[s] ??
    Colors.grey;

String two(int n) => n.toString().padLeft(2, '0');
String money(num n) => '${n.toStringAsFixed(2)} $cur';
String fmt(dynamic t) {
  if (t is! Timestamp) return '';
  final d = t.toDate();
  return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
}

int ts(M d) {
  final t = d['createdAt'];
  return t is Timestamp ? t.millisecondsSinceEpoch : DateTime.now().millisecondsSinceEpoch;
}

List<QD> byDate(List<QD> l) => List.of(l)..sort((a, b) => ts(b.data()).compareTo(ts(a.data())));
void snack(BuildContext c, String m) =>
    ScaffoldMessenger.of(c).showSnackBar(SnackBar(content: Text(m)));

bool isValidEmail(String s) {
  final v = s.trim().toLowerCase();
  final re = RegExp(r'^[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}$');
  if (!re.hasMatch(v)) return false;
  final domain = v.split('@').last;
  const blockedDomains = {
    'example.com',
    'test.com',
    'fake.com',
    'topup.app',
    'mailinator.com',
    'tempmail.com',
    '10minutemail.com',
    'guerrillamail.com',
  };
  return !blockedDomains.contains(domain);
}

String errMsg(Object e) {
  if (e is String) return e;
  if (e is FirebaseAuthException) {
    switch (e.code) {
      case 'email-already-in-use':
        return 'هذا البريد مسجّل مسبقاً';
      case 'wrong-password':
      case 'invalid-credential':
      case 'user-not-found':
      case 'invalid-email':
        return 'البريد الإلكتروني أو كلمة المرور غير صحيحة';
      case 'weak-password':
        return 'كلمة المرور ضعيفة (يجب أن تكون 6 أحرف أو أكثر)';
      case 'network-request-failed':
        return 'لا يوجد اتصال بالإنترنت';
      case 'too-many-requests':
        return 'محاولات كثيرة، حاول لاحقاً';
    }
    return 'خطأ في الحساب: ${e.code}';
  }
  if (e is FirebaseException) {
    if (e.code == 'unavailable' || e.code == 'network-request-failed') {
      return 'لا يوجد اتصال بالإنترنت';
    }
    if (e.code == 'permission-denied') return 'ليست لديك صلاحية لتنفيذ العملية';
    return 'خطأ: ${e.message ?? e.code}';
  }
  return 'حدث خطأ غير متوقع';
}

Future<bool> guard(BuildContext c, Future<dynamic> Function() f) async {
  try {
    await f();
    return true;
  } catch (e) {
    if (c.mounted) snack(c, errMsg(e));
    return false;
  }
}

Future<bool> ask(BuildContext c, String msg) async =>
    await showDialog<bool>(
      context: c,
      builder: (d) => AlertDialog(
        content: Text(msg),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('تأكيد')),
        ],
      ),
    ) ??
    false;

Future<String?> prompt(BuildContext c, String title) {
  final t = TextEditingController();
  return showDialog<String>(
    context: c,
    builder: (d) => AlertDialog(
      title: Text(title),
      content: TextField(controller: t, autofocus: true),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d), child: const Text('إلغاء')),
        FilledButton(onPressed: () => Navigator.pop(d, t.text.trim()), child: const Text('تأكيد')),
      ],
    ),
  );
}

Widget tf(TextEditingController c, String label,
        {TextInputType? type, bool pass = false, int lines = 1}) =>
    Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: TextField(
        controller: c,
        keyboardType: type,
        obscureText: pass,
        minLines: lines,
        maxLines: pass ? 1 : lines,
        decoration: InputDecoration(labelText: label, border: const OutlineInputBorder()),
      ),
    );

Widget pill(String s) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      decoration: BoxDecoration(
        color: stColor(s).withOpacity(0.15),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(stLabel[s] ?? s,
          style: TextStyle(color: stColor(s), fontWeight: FontWeight.bold, fontSize: 12)),
    );

void applyBalance(Transaction tx, DS us, double delta, String type, String reason,
    [String refId = '']) {
  final bal = (us.data()!['balance'] as num).toDouble();
  if (bal + delta < 0) throw 'الرصيد لا يكفي';
  tx.update(us.reference, {'balance': bal + delta});
  tx.set(db.collection('ledger').doc(), {
    'uid': us.id,
    'type': type,
    'before': bal,
    'amount': delta,
    'after': bal + delta,
    'reason': reason,
    'refId': refId,
    'createdAt': FieldValue.serverTimestamp(),
  });
}

class Q extends StatelessWidget {
  final Query<M> q;
  final Widget Function(List<QD>) b;
  const Q(this.q, this.b, {super.key});
  @override
  Widget build(BuildContext context) => StreamBuilder<QS>(
        stream: q.snapshots(),
        builder: (c, s) {
          if (s.hasError) {
            return Padding(padding: const EdgeInsets.all(16), child: Text(errMsg(s.error!)));
          }
          if (!s.hasData) {
            return const Padding(
                padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()));
          }
          return b(s.data!.docs);
        },
      );
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  String? err;
  if (!fbConfigured) {
    err = 'لم يتم إعداد Firebase بعد.\nعدّل الملف lib/firebase_config.dart وضع قيم مشروعك ثم أعد البناء.';
  } else {
    try {
      await Firebase.initializeApp(
        options: const FirebaseOptions(
          apiKey: fbApiKey,
          appId: fbAppId,
          messagingSenderId: fbSenderId,
          projectId: fbProjectId,
        ),
      );
    } catch (e) {
      err = 'تعذّر تشغيل Firebase: $e';
    }
  }
  runApp(App(error: err));
}

class App extends StatelessWidget {
  final String? error;
  const App({super.key, this.error});
  @override
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        title: 'شحن',
        locale: const Locale('ar'),
        supportedLocales: const [Locale('ar')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        theme: ThemeData(
          useMaterial3: true,
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF1E3A8A)),
          cardTheme: CardTheme(
            elevation: 1,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          ),
        ),
        home: error != null
            ? Scaffold(
                body: Center(
                    child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(error!, textAlign: TextAlign.center))))
            : const AuthGate(),
      );
}

class Loading extends StatelessWidget {
  final bool out;
  const Loading({super.key, this.out = false});
  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const CircularProgressIndicator(),
            if (out) TextButton(onPressed: auth.signOut, child: const Text('تسجيل الخروج')),
          ]),
        ),
      );
}

class VerifyEmailPage extends StatefulWidget {
  final User user;
  const VerifyEmailPage({super.key, required this.user});
  @override
  State<VerifyEmailPage> createState() => _VerifyEmailState();
}

class _VerifyEmailState extends State<VerifyEmailPage> {
  bool sending = false, checking = false;

  Future<void> resend() async {
    setState(() => sending = true);
    await guard(context, () async {
      await widget.user.sendEmailVerification();
      if (mounted) snack(context, 'تم إرسال رابط التحقق إلى ${widget.user.email}');
    });
    if (mounted) setState(() => sending = false);
  }

  Future<void> checkVerified() async {
    setState(() => checking = true);
    await guard(context, () async {
      await widget.user.reload();
      final refreshed = auth.currentUser;
      if (refreshed != null && refreshed.emailVerified) {
        await db.collection('users').doc(refreshed.uid).set(
          {'emailVerified': true},
          SetOptions(merge: true),
        );
        if (mounted) snack(context, 'تم تأكيد بريدك الإلكتروني بنجاح');
      } else {
        if (mounted) snack(context, 'لم يتم تأكيد البريد بعد، افتح بريدك واضغط على الرابط');
      }
    });
    if (mounted) setState(() => checking = false);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('تأكيد البريد الإلكتروني')),
        body: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.mark_email_unread_outlined,
                  size: 72, color: Theme.of(context).colorScheme.primary),
              const SizedBox(height: 16),
              const Text(
                'تم إرسال رابط تحقق إلى بريدك الإلكتروني الحقيقي:',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              SelectableText(widget.user.email ?? '',
                  style: const TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 12),
              const Text(
                'افتح صندوق الوارد (أو الرسائل غير المرغوب فيها Spam) واضغط على رابط التفعيل ثم اضغط "تحققت من التفعيل".',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 20),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: checking ? null : checkVerified,
                  child: checking
                      ? const SizedBox(
                          height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Text('تحققت من التفعيل'),
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton(
                  onPressed: sending ? null : resend,
                  child: Text(sending ? 'جاري الإرسال...' : 'إعادة إرسال رابط التحقق'),
                ),
              ),
              TextButton(
                onPressed: auth.signOut,
                child: const Text('تسجيل الخروج'),
              ),
            ],
          ),
        ),
      );
}

class AuthGate extends StatelessWidget {
  const AuthGate({super.key});
  @override
  Widget build(BuildContext context) => StreamBuilder<User?>(
        stream: auth.userChanges(),
        builder: (c, s) {
          if (s.connectionState == ConnectionState.waiting) return const Loading();
          final u = s.data;
          if (u == null) return const LoginPage();
          if (!u.emailVerified) return VerifyEmailPage(user: u);
          return StreamBuilder<DS>(
            stream: db.collection('users').doc(u.uid).snapshots(),
            builder: (c, d) {
              if (d.hasError) {
                return Scaffold(body: Center(child: Text(errMsg(d.error!))));
              }
              if (!d.hasData || !d.data!.exists) return const Loading(out: true);
              return HomePage(uid: u.uid, user: d.data!.data()!);
            },
          );
        },
      );
}

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});
  @override
  State<LoginPage> createState() => _LoginState();
}

class _LoginState extends State<LoginPage> {
  bool reg = false, busy = false;
  final n = TextEditingController(), c = TextEditingController(), p = TextEditingController();

  String email() => c.text.trim().toLowerCase();

  Future<void> go() async {
    final em = email();
    final pass = p.text;
    final name = n.text.trim();
    if (!isValidEmail(em)) {
      return snack(context, 'أدخل بريداً إلكترونياً حقيقياً وصحيحاً (مثال: name@gmail.com)');
    }
    if (pass.length < 6) {
      return snack(context, 'كلمة المرور يجب أن تكون 6 أحرف على الأقل');
    }
    if (reg && name.isEmpty) {
      return snack(context, 'أدخل الاسم الكامل');
    }
    setState(() => busy = true);
    await guard(context, () async {
      if (reg) {
        final cr = await auth.createUserWithEmailAndPassword(email: em, password: pass);
        await cr.user!.sendEmailVerification();
        await db.collection('users').doc(cr.user!.uid).set({
          'name': name,
          'contact': em,
          'emailVerified': false,
          'balance': 0,
          'role': 'user',
          'createdAt': FieldValue.serverTimestamp(),
        });
        if (mounted) {
          snack(context, 'تم إرسال رابط التحقق إلى بريدك الإلكتروني، فعّله قبل الدخول');
        }
      } else {
        final cred = await auth.signInWithEmailAndPassword(email: em, password: pass);
        if (!cred.user!.emailVerified) {
          await cred.user!.sendEmailVerification();
          if (mounted) {
            snack(context, 'بريدك غير مؤكد بعد، أرسلنا لك رابط تحقق جديد');
          }
        }
      }
    });
    if (mounted) setState(() => busy = false);
  }

  Future<void> forgot() async {
    final em = email();
    if (!isValidEmail(em)) {
      return snack(context, 'أدخل بريداً إلكترونياً صحيحاً لاستعادة كلمة المرور');
    }
    final ok = await guard(context, () => auth.sendPasswordResetEmail(email: em));
    if (ok && mounted) snack(context, 'تم إرسال رابط الاستعادة إلى بريدك');
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Column(children: [
                Icon(Icons.account_balance_wallet,
                    size: 72, color: Theme.of(context).colorScheme.primary),
                const SizedBox(height: 8),
                Text(reg ? 'إنشاء حساب جديد' : 'تسجيل الدخول',
                    style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
                const SizedBox(height: 16),
                if (reg) tf(n, 'الاسم'),
                tf(c, 'البريد الإلكتروني الحقيقي', type: TextInputType.emailAddress),
                tf(p, 'كلمة المرور (6 أحرف فأكثر)', pass: true),
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: busy ? null : go,
                    child: busy
                        ? const SizedBox(
                            height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2))
                        : Text(reg ? 'إنشاء الحساب وإرسال التفعيل' : 'دخول'),
                  ),
                ),
                TextButton(
                    onPressed: () => setState(() => reg = !reg),
                    child: Text(reg ? 'لدي حساب بالفعل' : 'إنشاء حساب جديد')),
                if (!reg) TextButton(onPressed: forgot, child: const Text('نسيت كلمة المرور؟')),
              ]),
            ),
          ),
        ),
      );
}

class HomePage extends StatefulWidget {
  final String uid;
  final M user;
  const HomePage({super.key, required this.uid, required this.user});
  @override
  State<HomePage> createState() => _HomeState();
}

class _HomeState extends State<HomePage> {
  int i = 0;
  final subs = <StreamSubscription>[];

  @override
  void initState() {
    super.initState();
    watch(db.collection('orders').where('uid', isEqualTo: widget.uid), 'طلبك');
    watch(db.collection('deposits').where('uid', isEqualTo: widget.uid), 'طلب الإيداع');
    if (widget.user['role'] == 'admin') adminWatch();
  }

  void watch(Query<M> q, String what) {
    var first = true;
    final st = <String, String>{};
    subs.add(q.snapshots().listen((s) {
      for (final d in s.docs) {
        final now = '${d.data()['status']}';
        if (!first && st[d.id] != null && st[d.id] != now && mounted) {
          snack(context, 'تحديث $what: ${stLabel[now] ?? now}');
        }
        st[d.id] = now;
      }
      first = false;
    }, onError: (_) {}));
  }

  void adminWatch() {
    for (final col in ['orders', 'deposits']) {
      var first = true;
      subs.add(db.collection(col).where('status', isEqualTo: 'pending').snapshots().listen((s) {
        if (!first && mounted && s.docChanges.any((e) => e.type == DocumentChangeType.added)) {
          SystemSound.play(SystemSoundType.alert);
          snack(context, col == 'orders' ? 'طلب شحن جديد' : 'طلب إيداع جديد');
        }
        first = false;
      }, onError: (_) {}));
    }
  }

  @override
  void dispose() {
    for (final s in subs) {
      s.cancel();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final admin = widget.user['role'] == 'admin';
    final pages = <Widget>[
      ShopTab(widget.user),
      OrdersTab(widget.uid),
      WalletTab(widget.uid, widget.user),
      AccountTab(widget.user),
      if (admin) const AdminPage(),
    ];
    const titles = ['المتجر', 'طلباتي', 'المحفظة', 'حسابي', 'الإدارة'];
    return Scaffold(
      appBar: AppBar(title: Text(titles[i])),
      body: pages[i],
      bottomNavigationBar: NavigationBar(
        selectedIndex: i,
        onDestinationSelected: (v) => setState(() => i = v),
        destinations: [
          const NavigationDestination(icon: Icon(Icons.storefront), label: 'المتجر'),
          const NavigationDestination(icon: Icon(Icons.receipt_long), label: 'طلباتي'),
          const NavigationDestination(icon: Icon(Icons.account_balance_wallet), label: 'المحفظة'),
          const NavigationDestination(icon: Icon(Icons.person), label: 'حسابي'),
          if (admin) const NavigationDestination(icon: Icon(Icons.admin_panel_settings), label: 'الإدارة'),
        ],
      ),
    );
  }
}

// ---------------- المتجر ----------------
class ShopTab extends StatefulWidget {
  final M user;
  const ShopTab(this.user, {super.key});
  @override
  State<ShopTab> createState() => _ShopState();
}

class _ShopState extends State<ShopTab> {
  String q = '';
  @override
  Widget build(BuildContext context) => ListView(
        padding: const EdgeInsets.all(12),
        children: [
          Card(
            color: Theme.of(context).colorScheme.primary,
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('أهلاً ${widget.user['name']}', style: const TextStyle(color: Colors.white70)),
                const SizedBox(height: 6),
                Text(money(widget.user['balance'] as num),
                    style: const TextStyle(
                        color: Colors.white, fontSize: 28, fontWeight: FontWeight.bold)),
                const Text('رصيد المحفظة', style: TextStyle(color: Colors.white70)),
              ]),
            ),
          ),
          StreamBuilder<DS>(
            stream: db.doc('settings/app').snapshots(),
            builder: (c, s) {
              final bn = (s.data?.data()?['banners'] ?? []) as List;
              if (bn.isEmpty) return const SizedBox();
              return SizedBox(
                height: 80,
                child: ListView(scrollDirection: Axis.horizontal, children: [
                  for (final b in bn)
                    Container(
                      width: 260,
                      margin: const EdgeInsets.only(left: 8, top: 8),
                      padding: const EdgeInsets.all(12),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.secondaryContainer,
                          borderRadius: BorderRadius.circular(14)),
                      child: Text('$b', textAlign: TextAlign.center),
                    ),
                ]),
              );
            },
          ),
          const SizedBox(height: 10),
          TextField(
            onChanged: (v) => setState(() => q = v.trim()),
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              hintText: 'ابحث عن لعبة أو تطبيق',
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
            ),
          ),
          Q(db.collection('categories'), (cats) => Q(db.collection('products'), (prods) {
                final cl = cats.where((e) => e.data()['active'] == true).toList()
                  ..sort((a, b) => ((a.data()['order'] ?? 0) as num)
                      .compareTo((b.data()['order'] ?? 0) as num));
                final out = <Widget>[];
                for (final cat in cl) {
                  final ps = prods.where((p) {
                    final d = p.data();
                    return d['active'] == true &&
                        d['categoryId'] == cat.id &&
                        (q.isEmpty || '${d['name']}'.toLowerCase().contains(q.toLowerCase()));
                  }).toList();
                  if (ps.isEmpty) continue;
                  out.add(Padding(
                    padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
                    child: Text('${cat.data()['name']}',
                        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
                  ));
                  out.add(GridView.count(
                    crossAxisCount: 2,
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    childAspectRatio: 1.25,
                    crossAxisSpacing: 10,
                    mainAxisSpacing: 10,
                    children: [for (final p in ps) productCard(context, p)],
                  ));
                }
                if (out.isEmpty) {
                  out.add(const Padding(
                      padding: EdgeInsets.all(32),
                      child: Center(child: Text('لا توجد منتجات متاحة حالياً'))));
                }
                return Column(crossAxisAlignment: CrossAxisAlignment.start, children: out);
              })),
        ],
      );
}

Widget productCard(BuildContext context, QD p) {
  final d = p.data();
  final prices = ((d['packages'] ?? []) as List).map((e) => (e['price'] as num).toDouble()).toList();
  final name = '${d['name']}';
  return Card(
    child: InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => ProductPage(p))),
      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
        CircleAvatar(child: Text(name.isEmpty ? '?' : name[0])),
        const SizedBox(height: 8),
        Text(name, textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.bold)),
        if (prices.isNotEmpty)
          Text('من ${money(prices.reduce((a, b) => a < b ? a : b))}',
              style: const TextStyle(fontSize: 12, color: Colors.grey)),
      ]),
    ),
  );
}

class ProductPage extends StatefulWidget {
  final QD p;
  const ProductPage(this.p, {super.key});
  @override
  State<ProductPage> createState() => _ProductState();
}

class _ProductState extends State<ProductPage> {
  int sel = -1;
  bool busy = false;
  final idCtl = TextEditingController();

  Future<void> buy() async {
    final d = widget.p.data();
    final pkgs = (d['packages'] ?? []) as List;
    if (sel < 0) return snack(context, 'اختر الباقة');
    final pid = idCtl.text.trim();
    if (pid.isEmpty) return snack(context, 'أدخل ${d['idLabel'] ?? 'ID اللاعب'}');
    final pkgName = '${pkgs[sel]['name']}';
    if (!await ask(context, 'تأكيد شراء "$pkgName" بسعر ${money(pkgs[sel]['price'] as num)}؟')) return;
    setState(() => busy = true);
    final uid = auth.currentUser!.uid;
    final uRef = db.collection('users').doc(uid);
    final oRef = db.collection('orders').doc();
    final lRef = db.collection('ledger').doc();
    final ok = await guard(context, () => db.runTransaction((tx) async {
          final ps = await tx.get(widget.p.reference);
          final us = await tx.get(uRef);
          final pd = ps.data()!;
          if (pd['active'] != true) throw 'المنتج غير متاح حالياً';
          final list = (pd['packages'] ?? []) as List;
          if (sel >= list.length || list[sel]['name'] != pkgName) {
            throw 'تغيّرت الباقات، أعد فتح الصفحة';
          }
          final price = (list[sel]['price'] as num).toDouble();
          final cost = ((list[sel]['cost'] ?? 0) as num).toDouble();
          final bal = (us.data()!['balance'] as num).toDouble();
          if (bal < price) throw 'الرصيد غير كافٍ، اشحن محفظتك أولاً';
          final ref = oRef.id.substring(0, 8).toUpperCase();
          tx.update(uRef, {'balance': bal - price, 'lastOrder': oRef.id});
          tx.set(oRef, {
            'uid': uid,
            'userName': us.data()!['name'],
            'productId': ps.id,
            'productName': pd['name'],
            'pkgIndex': sel,
            'pkgName': pkgName,
            'price': price,
            'cost': cost,
            'playerId': pid,
            'status': 'pending',
            'ref': ref,
            'createdAt': FieldValue.serverTimestamp(),
          });
          tx.set(lRef, {
            'uid': uid,
            'type': 'purchase',
            'before': bal,
            'amount': -price,
            'after': bal - price,
            'reason': 'شراء ${pd['name']} - $pkgName',
            'refId': oRef.id,
            'createdAt': FieldValue.serverTimestamp(),
          });
        }));
    if (!mounted) return;
    setState(() => busy = false);
    if (ok) {
      Navigator.pop(context);
      snack(context, 'تم إنشاء الطلب بنجاح');
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.p.data();
    final pkgs = (d['packages'] ?? []) as List;
    return Scaffold(
      appBar: AppBar(title: Text('${d['name']}')),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        for (var k = 0; k < pkgs.length; k++)
          Card(
            color: sel == k ? Theme.of(context).colorScheme.primaryContainer : null,
            child: ListTile(
              leading: Icon(sel == k ? Icons.check_circle : Icons.circle_outlined),
              title: Text('${pkgs[k]['name']}'),
              trailing: Text(money(pkgs[k]['price'] as num),
                  style: const TextStyle(fontWeight: FontWeight.bold)),
              onTap: () => setState(() => sel = k),
            ),
          ),
        const SizedBox(height: 8),
        tf(idCtl, '${d['idLabel'] ?? 'ID اللاعب'}'),
        const SizedBox(height: 8),
        FilledButton(
          onPressed: busy ? null : buy,
          child: busy
              ? const SizedBox(height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : const Text('تأكيد الشراء'),
        ),
      ]),
    );
  }
}

// ---------------- الطلبات ----------------
class OrdersTab extends StatelessWidget {
  final String uid;
  const OrdersTab(this.uid, {super.key});
  @override
  Widget build(BuildContext context) => Q(db.collection('orders').where('uid', isEqualTo: uid), (l) {
        final o = byDate(l);
        if (o.isEmpty) return const Center(child: Text('لا توجد طلبات بعد'));
        return ListView(padding: const EdgeInsets.all(12), children: [
          for (final e in o)
            Card(
              child: ListTile(
                title: Text('${e['productName']} - ${e['pkgName']}'),
                subtitle: Text(
                    'رقم الطلب: ${e['ref']}\n${fmt(e['createdAt'])}${e.data()['note'] != null ? '\nالسبب: ${e['note']} (تم استرجاع الرصيد)' : ''}'),
                isThreeLine: true,
                trailing: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [Text(money(e['price'] as num)), pill('${e['status']}')]),
              ),
            ),
        ]);
      });
}

// ---------------- المحفظة ----------------
class WalletTab extends StatefulWidget {
  final String uid;
  final M user;
  const WalletTab(this.uid, this.user, {super.key});
  @override
  State<WalletTab> createState() => _WalletState();
}

class _WalletState extends State<WalletTab> {
  String? method, receipt;
  bool busy = false;
  final amt = TextEditingController(), op = TextEditingController();

  Future<void> pick() async {
    final x = await ImagePicker()
        .pickImage(source: ImageSource.gallery, maxWidth: 900, imageQuality: 55);
    if (x == null) return;
    final b = await x.readAsBytes();
    if (b.length > 500000) return snack(context, 'الصورة كبيرة، اختر صورة أصغر');
    setState(() => receipt = base64Encode(b));
  }

  Future<void> send() async {
    final a = double.tryParse(amt.text.trim());
    if (method == null) return snack(context, 'اختر وسيلة الدفع');
    if (a == null || a <= 0) return snack(context, 'أدخل مبلغاً صحيحاً');
    if (op.text.trim().isEmpty) return snack(context, 'أدخل رقم العملية');
    if (receipt == null) return snack(context, 'ارفع صورة الإيصال');
    setState(() => busy = true);
    final ok = await guard(context, () => db.collection('deposits').add({
          'uid': widget.uid,
          'userName': widget.user['name'],
          'amount': a,
          'method': method,
          'opNumber': op.text.trim(),
          'receipt': receipt,
          'status': 'pending',
          'createdAt': FieldValue.serverTimestamp(),
        }));
    if (!mounted) return;
    setState(() => busy = false);
    if (ok) {
      amt.clear();
      op.clear();
      setState(() => receipt = null);
      snack(context, 'تم إرسال الطلب وهو قيد المراجعة');
    }
  }

  @override
  Widget build(BuildContext context) => ListView(padding: const EdgeInsets.all(12), children: [
        const Text('شحن الرصيد', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        StreamBuilder<DS>(
          stream: db.doc('settings/app').snapshots(),
          builder: (c, s) {
            final ms = (s.data?.data()?['methods'] ?? []) as List;
            if (ms.isEmpty) {
              return const Padding(
                  padding: EdgeInsets.all(12), child: Text('لم تُضف الإدارة وسائل دفع بعد'));
            }
            final cur0 = ms.cast().where((m) => m['name'] == method).toList();
            return Column(children: [
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                value: cur0.isEmpty ? null : method,
                items: [
                  for (final m in ms) DropdownMenuItem(value: '${m['name']}', child: Text('${m['name']}'))
                ],
                onChanged: (v) => setState(() => method = v),
                decoration: const InputDecoration(
                    labelText: 'وسيلة الدفع', border: OutlineInputBorder()),
              ),
              if (cur0.isNotEmpty)
                Card(
                  child: ListTile(
                    title: SelectableText('${cur0.first['details']}'),
                    trailing: IconButton(
                      icon: const Icon(Icons.copy),
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: '${cur0.first['details']}'));
                        snack(context, 'تم النسخ');
                      },
                    ),
                  ),
                ),
            ]);
          },
        ),
        tf(amt, 'المبلغ المحوَّل', type: const TextInputType.numberWithOptions(decimal: true)),
        tf(op, 'رقم العملية'),
        OutlinedButton.icon(
          onPressed: pick,
          icon: const Icon(Icons.image),
          label: Text(receipt == null ? 'رفع صورة الإيصال' : 'تم اختيار الصورة (اضغط للتغيير)'),
        ),
        const SizedBox(height: 8),
        FilledButton(
          onPressed: busy ? null : send,
          child: busy
              ? const SizedBox(height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : const Text('إرسال طلب الإيداع'),
        ),
        const Divider(height: 32),
        const Text('طلبات الإيداع', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        Q(db.collection('deposits').where('uid', isEqualTo: widget.uid), (l) => Column(children: [
              for (final e in byDate(l).take(15))
                ListTile(
                  title: Text(money(e['amount'] as num)),
                  subtitle: Text(
                      '${e['method']} - ${fmt(e['createdAt'])}${e.data()['reason'] != null ? '\nالسبب: ${e['reason']}' : ''}'),
                  trailing: pill('${e['status']}'),
                ),
            ])),
        const Divider(height: 32),
        const Text('كشف الحساب', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        Q(db.collection('ledger').where('uid', isEqualTo: widget.uid), (l) => Column(children: [
              for (final e in byDate(l).take(20)) ledgerTile(e.data()),
            ])),
      ]);
}

Widget ledgerTile(M d) {
  final a = (d['amount'] as num).toDouble();
  return ListTile(
    dense: true,
    title: Text('${ledgerLabel[d['type']] ?? d['type']} - ${d['reason'] ?? ''}'),
    subtitle: Text('${fmt(d['createdAt'])}\nقبل: ${money(d['before'] as num)}  بعد: ${money(d['after'] as num)}'),
    isThreeLine: true,
    trailing: Text('${a >= 0 ? '+' : ''}${a.toStringAsFixed(2)}',
        style: TextStyle(color: a >= 0 ? Colors.green : Colors.red, fontWeight: FontWeight.bold)),
  );
}

// ---------------- الحساب ----------------
class AccountTab extends StatelessWidget {
  final M user;
  const AccountTab(this.user, {super.key});

  Future<void> support(BuildContext c) async {
    await guard(c, () async {
      final s = await db.doc('settings/app').get();
      final n = '${s.data()?['whatsapp'] ?? ''}'.replaceAll(RegExp(r'[^0-9]'), '');
      if (n.isEmpty) throw 'لم يتم تحديد رقم الدعم بعد';
      final ok = await launchUrl(Uri.parse('https://wa.me/$n'), mode: LaunchMode.externalApplication);
      if (!ok) throw 'تعذّر فتح واتساب';
    });
  }

  @override
  Widget build(BuildContext context) => ListView(padding: const EdgeInsets.all(12), children: [
        Card(
          child: ListTile(
            leading: const CircleAvatar(child: Icon(Icons.person)),
            title: Text('${user['name']}'),
            subtitle: Text('${user['contact']}'),
            trailing: Text(money(user['balance'] as num)),
          ),
        ),
        const SizedBox(height: 8),
        FilledButton.icon(
            onPressed: () => support(context),
            icon: const Icon(Icons.support_agent),
            label: const Text('تواصل مع الدعم الفني (واتساب)')),
        const SizedBox(height: 8),
        OutlinedButton.icon(
            onPressed: auth.signOut,
            icon: const Icon(Icons.logout),
            label: const Text('تسجيل الخروج')),
      ]);
}

// ---------------- الإدارة ----------------
class AdminPage extends StatelessWidget {
  const AdminPage({super.key});
  @override
  Widget build(BuildContext context) => DefaultTabController(
        length: 6,
        child: Column(children: [
          const TabBar(isScrollable: true, tabs: [
            Tab(text: 'الإيداعات'),
            Tab(text: 'الطلبات'),
            Tab(text: 'المنتجات'),
            Tab(text: 'المستخدمون'),
            Tab(text: 'الإعدادات'),
            Tab(text: 'التقارير'),
          ]),
          const Expanded(
            child: TabBarView(children: [
              AdminDeposits(),
              AdminOrders(),
              AdminCatalog(),
              AdminUsers(),
              AdminSettings(),
              AdminReports(),
            ]),
          ),
        ]),
      );
}

int pendingFirst(QD a, QD b) {
  final pa = a.data()['status'] == 'pending' ? 0 : 1;
  final pb = b.data()['status'] == 'pending' ? 0 : 1;
  return pa != pb ? pa.compareTo(pb) : ts(b.data()).compareTo(ts(a.data()));
}

class AdminDeposits extends StatelessWidget {
  const AdminDeposits({super.key});

  Future<void> approve(BuildContext c, QD d) async {
    final ok = await guard(c, () => db.runTransaction((tx) async {
          final ds = await tx.get(d.reference);
          final dd = ds.data()!;
          if (dd['status'] != 'pending') throw 'تمت معالجة الطلب مسبقاً';
          final us = await tx.get(db.collection('users').doc(dd['uid']));
          applyBalance(tx, us, (dd['amount'] as num).toDouble(), 'deposit',
              'إيداع عبر ${dd['method']} (${dd['opNumber']})', ds.id);
          tx.update(ds.reference,
              {'status': 'approved', 'handledAt': FieldValue.serverTimestamp()});
        }));
    if (ok && c.mounted) snack(c, 'تمت إضافة الرصيد');
  }

  Future<void> reject(BuildContext c, QD d) async {
    final why = await prompt(c, 'سبب الرفض');
    if (why == null || !c.mounted) return;
    await guard(c, () => db.runTransaction((tx) async {
          final ds = await tx.get(d.reference);
          if (ds.data()!['status'] != 'pending') throw 'تمت معالجة الطلب مسبقاً';
          tx.update(ds.reference, {
            'status': 'rejected',
            'reason': why.isEmpty ? 'بدون سبب' : why,
            'handledAt': FieldValue.serverTimestamp(),
          });
        }));
  }

  @override
  Widget build(BuildContext context) => Q(db.collection('deposits'), (l) {
        final s = List.of(l)..sort(pendingFirst);
        if (s.isEmpty) return const Center(child: Text('لا توجد طلبات إيداع'));
        return ListView(padding: const EdgeInsets.all(12), children: [
          for (final e in s.take(100))
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Expanded(
                        child: Text('${e['userName']} - ${money(e['amount'] as num)}',
                            style: const TextStyle(fontWeight: FontWeight.bold))),
                    pill('${e['status']}'),
                  ]),
                  Text('${e['method']} | رقم العملية: ${e['opNumber']}\n${fmt(e['createdAt'])}'),
                  const SizedBox(height: 6),
                  InkWell(
                    onTap: () => showDialog(
                        context: context,
                        builder: (_) => Dialog(
                            child: InteractiveViewer(
                                child: Image.memory(base64Decode('${e['receipt']}'))))),
                    child: Image.memory(base64Decode('${e['receipt']}'),
                        height: 140, fit: BoxFit.cover, gaplessPlayback: true),
                  ),
                  if (e['status'] == 'pending')
                    Row(children: [
                      Expanded(
                          child: FilledButton(
                              onPressed: () => approve(context, e), child: const Text('قبول'))),
                      const SizedBox(width: 8),
                      Expanded(
                          child: OutlinedButton(
                              onPressed: () => reject(context, e), child: const Text('رفض'))),
                    ]),
                ]),
              ),
            ),
        ]);
      });
}

class AdminOrders extends StatelessWidget {
  const AdminOrders({super.key});

  Future<void> setSt(BuildContext c, QD o, String st) async {
    await guard(c, () => db.runTransaction((tx) async {
          final s = await tx.get(o.reference);
          final cs = s.data()!['status'];
          if (cs == 'done' || cs == 'rejected') throw 'الطلب مغلق مسبقاً';
          tx.update(s.reference, {'status': st, 'handledAt': FieldValue.serverTimestamp()});
        }));
  }

  Future<void> rejectOrder(BuildContext c, QD o) async {
    final why = await prompt(c, 'سبب الرفض (سيعود الرصيد للعميل)');
    if (why == null || !c.mounted) return;
    await guard(c, () => db.runTransaction((tx) async {
          final s = await tx.get(o.reference);
          final d = s.data()!;
          if (d['status'] == 'done' || d['status'] == 'rejected') throw 'الطلب مغلق مسبقاً';
          final us = await tx.get(db.collection('users').doc(d['uid']));
          applyBalance(tx, us, (d['price'] as num).toDouble(), 'refund',
              'استرجاع طلب ${d['ref']}', s.id);
          tx.update(s.reference, {
            'status': 'rejected',
            'note': why.isEmpty ? 'بدون سبب' : why,
            'handledAt': FieldValue.serverTimestamp(),
          });
        }));
  }

  @override
  Widget build(BuildContext context) => Q(db.collection('orders'), (l) {
        final s = List.of(l)..sort(pendingFirst);
        if (s.isEmpty) return const Center(child: Text('لا توجد طلبات'));
        return ListView(padding: const EdgeInsets.all(12), children: [
          for (final e in s.take(100))
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Expanded(
                        child: Text('${e['productName']} - ${e['pkgName']}',
                            style: const TextStyle(fontWeight: FontWeight.bold))),
                    pill('${e['status']}'),
                  ]),
                  Text('العميل: ${e['userName']} | ${money(e['price'] as num)}\nرقم الطلب: ${e['ref']} | ${fmt(e['createdAt'])}'),
                  Row(children: [
                    Expanded(child: SelectableText('ID: ${e['playerId']}')),
                    IconButton(
                      icon: const Icon(Icons.copy),
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: '${e['playerId']}'));
                        snack(context, 'تم نسخ ID');
                      },
                    ),
                  ]),
                  if (e['status'] == 'pending' || e['status'] == 'processing')
                    Wrap(spacing: 8, children: [
                      if (e['status'] == 'pending')
                        OutlinedButton(
                            onPressed: () => setSt(context, e, 'processing'),
                            child: const Text('قيد التنفيذ')),
                      FilledButton(
                          onPressed: () => setSt(context, e, 'done'), child: const Text('مكتمل')),
                      OutlinedButton(
                          onPressed: () => rejectOrder(context, e), child: const Text('رفض')),
                    ]),
                ]),
              ),
            ),
        ]);
      });
}

List<M> parsePk(String t) {
  final out = <M>[];
  for (final l in t.split('\n')) {
    if (l.trim().isEmpty) continue;
    final p = l.split('|').map((x) => x.trim()).toList();
    final price = p.length > 1 ? double.tryParse(p[1]) : null;
    if (p[0].isEmpty || price == null || price <= 0) throw 'سطر غير صحيح: $l';
    out.add({
      'name': p[0],
      'price': price,
      'cost': p.length > 2 ? (double.tryParse(p[2]) ?? 0.0) : 0.0,
    });
  }
  if (out.isEmpty) throw 'أضف باقة واحدة على الأقل';
  return out;
}

Future<void> catDialog(BuildContext c, [QD? e]) async {
  final n = TextEditingController(text: '${e?.data()['name'] ?? ''}');
  final o = TextEditingController(text: '${e?.data()['order'] ?? 0}');
  bool act = e?.data()['active'] ?? true;
  await showDialog(
    context: c,
    builder: (_) => StatefulBuilder(
      builder: (ctx, set) => AlertDialog(
        title: Text(e == null ? 'قسم جديد' : 'تعديل القسم'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          tf(n, 'اسم القسم'),
          tf(o, 'الترتيب', type: TextInputType.number),
          SwitchListTile(value: act, onChanged: (v) => set(() => act = v), title: const Text('مفعّل')),
        ]),
        actions: [
          if (e != null)
            TextButton(
              onPressed: () async {
                if (await ask(ctx, 'حذف القسم؟')) {
                  await guard(ctx, () => e.reference.delete());
                  if (ctx.mounted) Navigator.pop(ctx);
                }
              },
              child: const Text('حذف'),
            ),
          FilledButton(
            onPressed: () async {
              if (n.text.trim().isEmpty) return;
              final ok = await guard(
                  ctx,
                  () => (e?.reference ?? db.collection('categories').doc()).set({
                        'name': n.text.trim(),
                        'order': int.tryParse(o.text) ?? 0,
                        'active': act,
                      }));
              if (ok && ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('حفظ'),
          ),
        ],
      ),
    ),
  );
}

Future<void> prodDialog(BuildContext c, List<QD> cats, [QD? e]) async {
  if (cats.isEmpty) return snack(c, 'أضف قسماً أولاً');
  final d = e?.data();
  final n = TextEditingController(text: '${d?['name'] ?? ''}');
  final lbl = TextEditingController(text: '${d?['idLabel'] ?? 'ID اللاعب'}');
  final pk = TextEditingController(
      text: ((d?['packages'] ?? []) as List)
          .map((x) => '${x['name']}|${x['price']}|${x['cost'] ?? 0}')
          .join('\n'));
  String? cat = d?['categoryId'];
  if (cat == null || !cats.any((k) => k.id == cat)) cat = cats.first.id;
  bool act = d?['active'] ?? true;
  await showDialog(
    context: c,
    builder: (_) => StatefulBuilder(
      builder: (ctx, set) => AlertDialog(
        title: Text(e == null ? 'منتج جديد' : 'تعديل المنتج'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            tf(n, 'اسم اللعبة / التطبيق'),
            DropdownButtonFormField<String>(
              value: cat,
              items: [
                for (final k in cats) DropdownMenuItem(value: k.id, child: Text('${k.data()['name']}'))
              ],
              onChanged: (v) => set(() => cat = v),
              decoration: const InputDecoration(labelText: 'القسم', border: OutlineInputBorder()),
            ),
            tf(lbl, 'اسم الحقل المطلوب من العميل'),
            tf(pk, 'الباقات: سطر لكل باقة بالشكل\nالاسم|السعر|التكلفة (اختياري)', lines: 5),
            SwitchListTile(value: act, onChanged: (v) => set(() => act = v), title: const Text('مفعّل')),
          ]),
        ),
        actions: [
          if (e != null)
            TextButton(
              onPressed: () async {
                if (await ask(ctx, 'حذف المنتج؟')) {
                  await guard(ctx, () => e.reference.delete());
                  if (ctx.mounted) Navigator.pop(ctx);
                }
              },
              child: const Text('حذف'),
            ),
          FilledButton(
            onPressed: () async {
              if (n.text.trim().isEmpty) return;
              final ok = await guard(
                  ctx,
                  () => (e?.reference ?? db.collection('products').doc()).set({
                        'name': n.text.trim(),
                        'categoryId': cat,
                        'idLabel': lbl.text.trim().isEmpty ? 'ID اللاعب' : lbl.text.trim(),
                        'packages': parsePk(pk.text),
                        'active': act,
                      }));
              if (ok && ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('حفظ'),
          ),
        ],
      ),
    ),
  );
}

class AdminCatalog extends StatelessWidget {
  const AdminCatalog({super.key});
  @override
  Widget build(BuildContext context) => Q(db.collection('categories'), (cats) {
        final cl = List.of(cats)
          ..sort((a, b) => ((a.data()['order'] ?? 0) as num).compareTo((b.data()['order'] ?? 0) as num));
        return Q(db.collection('products'), (prods) => ListView(padding: const EdgeInsets.all(12), children: [
              Row(children: [
                Expanded(
                    child: FilledButton.icon(
                        onPressed: () => catDialog(context),
                        icon: const Icon(Icons.add),
                        label: const Text('قسم'))),
                const SizedBox(width: 8),
                Expanded(
                    child: FilledButton.icon(
                        onPressed: () => prodDialog(context, cl),
                        icon: const Icon(Icons.add),
                        label: const Text('منتج'))),
              ]),
              for (final k in cl) ...[
                ListTile(
                  title: Text('${k.data()['name']}', style: const TextStyle(fontWeight: FontWeight.bold)),
