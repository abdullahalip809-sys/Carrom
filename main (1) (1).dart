import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';

import 'ads.dart';

// ---------------------------------------------------------------------------
// Board constants (sab kuch 800x800 ke "world units" me hai)
// ---------------------------------------------------------------------------
const double boardSize = 800;
const double frameSize = 40;
const double totalSize = boardSize + 2 * frameSize;
const double coinR = 15;
const double strikerR = 21;
const double pocketR = 32;
const double pocketInset = 30;
const double wallBounce = 0.78;
const double maxPower = 2600;
const double bottomY = 690;
const double topY = 110;
const double baseMinX = 160;
const double baseMaxX = 640;
const Offset boardCenter = Offset(boardSize / 2, boardSize / 2);

const List<Offset> pockets = [
  Offset(pocketInset, pocketInset),
  Offset(boardSize - pocketInset, pocketInset),
  Offset(pocketInset, boardSize - pocketInset),
  Offset(boardSize - pocketInset, boardSize - pocketInset),
];

const Color gold = Color(0xFFF5D58A);
const Color goldDeep = Color(0xFFD9A441);

/// Vector [v] ko [a] radian (clockwise) ghumata hai.
Offset rot(Offset v, double a) {
  final c = cos(a);
  final s = sin(a);
  return Offset(v.dx * c - v.dy * s, v.dx * s + v.dy * c);
}

/// Seat: 0 = neeche, 1 = daayen, 2 = upar, 3 = baayen.
/// "Local" point wo hai jo is seat ka khiladi apni screen par dekhta hai
/// (khiladi hamesha neeche hota hai). Isse world point nikalta hai.
Offset localToWorld(int seat, Offset l) =>
    boardCenter + rot(l - boardCenter, -seat * pi / 2);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await MobileAds.instance.initialize();
  runApp(const CarromApp());
}

class CarromApp extends StatelessWidget {
  const CarromApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Carrom',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF8A5A2F),
          brightness: Brightness.dark,
        ),
      ),
      home: const HomeScreen(),
    );
  }
}

// ---------------------------------------------------------------------------
// Game modes
// ---------------------------------------------------------------------------
class GameMode {
  final String title;
  final String subtitle;
  final IconData icon;
  final List<String> names;
  final Set<int> ai;

  const GameMode({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.names,
    required this.ai,
  });

  int get n => names.length;
}

const List<GameMode> gameModes = [
  GameMode(
    title: 'Computer के साथ खेलो',
    subtitle: '1 खिलाड़ी',
    icon: Icons.smart_toy_rounded,
    names: ['आप', 'Computer'],
    ai: {1},
  ),
  GameMode(
    title: '2 Players',
    subtitle: 'दोस्त के साथ, एक ही फ़ोन पर',
    icon: Icons.people_alt_rounded,
    names: ['Player 1', 'Player 2'],
    ai: {},
  ),
  GameMode(
    title: '4 Players',
    subtitle: 'चार दोस्त, दो टीम (1+3 vs 2+4)',
    icon: Icons.groups_rounded,
    names: ['Player 1', 'Player 2', 'Player 3', 'Player 4'],
    ai: {},
  ),
  GameMode(
    title: '4 Players: आप + 3 Computer',
    subtitle: 'आप और साथी Computer vs 2 Computer',
    icon: Icons.diversity_3_rounded,
    names: ['आप', 'Computer 1', 'आपका साथी', 'Computer 2'],
    ai: {1, 2, 3},
  ),
];

// ---------------------------------------------------------------------------
// Physics objects
// ---------------------------------------------------------------------------
enum CoinType { white, black, queen, striker }

class Piece {
  Offset pos;
  Offset vel = Offset.zero;
  final CoinType type;
  final double r;
  final double mass;
  bool active = true;

  Piece(this.pos, this.type)
      : r = type == CoinType.striker ? strikerR : coinR,
        mass = type == CoinType.striker ? 2.0 : 1.0;
}

/// Coin pocket hone par chhota sa chamakta ring.
class Fx {
  final Offset pos;
  final Color color;
  double age = 0;
  Fx(this.pos, this.color);
}

List<Piece> initialCoins() {
  final list = <Piece>[];
  list.add(Piece(boardCenter, CoinType.queen));
  for (int i = 0; i < 6; i++) {
    final a = pi / 3 * i;
    list.add(Piece(
      boardCenter + Offset(cos(a), sin(a)) * 31.5,
      i.isEven ? CoinType.white : CoinType.black,
    ));
  }
  for (int i = 0; i < 12; i++) {
    final a = pi / 6 * i;
    list.add(Piece(
      boardCenter + Offset(cos(a), sin(a)) * 63,
      i.isEven ? CoinType.black : CoinType.white,
    ));
  }
  return list;
}

double distPointSeg(Offset p, Offset a, Offset b) {
  final ab = b - a;
  final len2 = ab.dx * ab.dx + ab.dy * ab.dy;
  if (len2 == 0) return (p - a).distance;
  final ap = p - a;
  double t = (ap.dx * ab.dx + ap.dy * ab.dy) / len2;
  t = t.clamp(0.0, 1.0).toDouble();
  return (p - (a + ab * t)).distance;
}

enum Phase { placing, moving, over }

class _AiPlan {
  final double x;
  final Offset dir;
  final double power;
  _AiPlan(this.x, this.dir, this.power);
}

// ---------------------------------------------------------------------------
// Home screen
// ---------------------------------------------------------------------------
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _spin;
  final List<Piece> _logoCoins = initialCoins();

  @override
  void initState() {
    super.initState();
    _spin = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 40),
    )..repeat();
  }

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  void _start(GameMode m) {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => GameScreen(mode: m)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final w = MediaQuery.of(context).size.width;
    final logo = min(w * 0.5, 210.0);
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: RadialGradient(
            center: Alignment(0, -0.5),
            radius: 1.2,
            colors: [Color(0xFF5A3A1E), Color(0xFF2B1C10), Color(0xFF140C06)],
            stops: [0.0, 0.6, 1.0],
          ),
        ),
        child: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 20, vertical: 12),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ShaderMask(
                          shaderCallback: (r) => const LinearGradient(
                            colors: [Color(0xFFFFF1C1), goldDeep],
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                          ).createShader(r),
                          child: const Text(
                            'कैरम',
                            style: TextStyle(
                              fontSize: 60,
                              height: 1.1,
                              fontWeight: FontWeight.w900,
                              color: Colors.white,
                              shadows: [
                                Shadow(
                                    color: Colors.black54,
                                    blurRadius: 12,
                                    offset: Offset(0, 4)),
                              ],
                            ),
                          ),
                        ),
                        const Text(
                          'C A R R O M',
                          style: TextStyle(
                            fontSize: 16,
                            letterSpacing: 6,
                            color: Color(0xFFD9B26B),
                          ),
                        ),
                        const SizedBox(height: 18),
                        AnimatedBuilder(
                          animation: _spin,
                          builder: (_, __) => SizedBox(
                            width: logo,
                            height: logo,
                            child: CustomPaint(
                              painter: BoardPainter(
                                coins: _logoCoins,
                                striker: null,
                                angle: _spin.value * 2 * pi,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 26),
                        for (final m in gameModes) _modeCard(m),
                      ],
                    ),
                  ),
                ),
              ),
              const BannerAdWidget(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _modeCard(GameMode m) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: () => _start(m),
          child: Ink(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(18),
              gradient: const LinearGradient(
                colors: [Color(0xFF8A5A2F), Color(0xFF5E3918)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              border: Border.all(color: goldDeep.withAlpha(150), width: 1.5),
              boxShadow: const [
                BoxShadow(
                    color: Colors.black54, blurRadius: 10, offset: Offset(0, 5)),
              ],
            ),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Row(
              children: [
                Container(
                  width: 46,
                  height: 46,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.black.withAlpha(60),
                    border: Border.all(color: gold, width: 1.5),
                  ),
                  child: Icon(m.icon, color: gold, size: 26),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        m.title,
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        m.subtitle,
                        style: const TextStyle(
                            fontSize: 12.5, color: Color(0xFFEBCB8B)),
                      ),
                    ],
                  ),
                ),
                const Icon(Icons.play_circle_fill_rounded,
                    color: gold, size: 32),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Game screen
// ---------------------------------------------------------------------------
class GameScreen extends StatefulWidget {
  final GameMode mode;
  const GameScreen({super.key, required this.mode});

  @override
  State<GameScreen> createState() => _GameScreenState();
}

class _GameScreenState extends State<GameScreen>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  Duration _last = Duration.zero;
  final Random _rnd = Random();
  final InterstitialManager _interstitial = InterstitialManager();
  final RewardedManager _rewarded = RewardedManager();
  final List<bool> rewardUsed = [false, false, false, false];

  final List<Piece> coins = [];
  final List<Fx> fxs = [];
  late Piece striker;

  GameMode get mode => widget.mode;
  int get n => mode.n;
  bool isAi(int i) => mode.ai.contains(i);

  /// 2 khiladi: neeche aur upar. 4 khiladi: char taraf.
  int seatOf(int i) => n == 2 ? i * 2 : i;

  /// Team: even number wale = White, odd = Black.
  CoinType typeOf(int i) => i % 2 == 0 ? CoinType.white : CoinType.black;

  int current = 0;
  Phase phase = Phase.placing;
  double strikerX = 400;
  int queenOwner = -1;
  String message = '';

  // Board ghumne ka angle (radian). target = jis seat ki baari hai.
  double viewAngle = 0;
  double targetAngle = 0;
  bool get _rotating => (targetAngle - viewAngle).abs() > 0.02;

  Offset? dragStart;
  Offset? dragNow;
  double _scale = 1;

  bool strikerPocketedThisShot = false;
  final List<CoinType> pocketedThisShot = [];
  int _gameId = 0;

  @override
  void initState() {
    super.initState();
    _interstitial.load();
    _rewarded.load();
    _newGame();
    _ticker = createTicker(_onTick)..start();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _interstitial.dispose();
    _rewarded.dispose();
    super.dispose();
  }

  // ----------------------------------------------------------------- setup
  void _newGame() {
    _gameId++;
    coins
      ..clear()
      ..addAll(initialCoins());
    fxs.clear();
    striker = Piece(const Offset(400, bottomY), CoinType.striker);
    current = 0;
    queenOwner = -1;
    for (int i = 0; i < rewardUsed.length; i++) {
      rewardUsed[i] = false;
    }
    phase = Phase.placing;
    message = '';
    dragStart = null;
    dragNow = null;
    viewAngle = 0;
    targetAngle = 0;
    strikerPocketedThisShot = false;
    pocketedThisShot.clear();
    _prepareStriker();
    _scheduleAi();
  }

  /// Board ko is khiladi ki taraf ghumao (sabse chhota raasta).
  void _faceCurrent() {
    final base = seatOf(current) * pi / 2;
    double d = (base - targetAngle) % (2 * pi);
    if (d > pi) d -= 2 * pi;
    targetAngle += d;
  }

  void _prepareStriker() {
    strikerX = 400;
    _placeStriker();
  }

  void _placeStriker() {
    striker.active = true;
    striker.vel = Offset.zero;
    striker.pos = localToWorld(seatOf(current), Offset(strikerX, bottomY));
  }

  bool _strikerBlocked() {
    return coins.any(
      (c) => c.active && (c.pos - striker.pos).distance < c.r + strikerR + 1,
    );
  }

  int _outCount(CoinType t) =>
      coins.where((c) => c.type == t && !c.active).length;

  // ------------------------------------------------------------- game loop
  void _onTick(Duration elapsed) {
    final double dt =
        ((elapsed - _last).inMicroseconds / 1e6).clamp(0.0, 0.034).toDouble();
    _last = elapsed;
    bool dirty = false;

    final diff = targetAngle - viewAngle;
    if (diff != 0) {
      if (diff.abs() < 0.002) {
        viewAngle = targetAngle;
      } else {
        viewAngle += diff * (1 - exp(-9 * dt));
      }
      dirty = true;
    }

    if (fxs.isNotEmpty) {
      for (final f in fxs) {
        f.age += dt;
      }
      fxs.removeWhere((f) => f.age > 0.7);
      dirty = true;
    }

    if (phase == Phase.moving) {
      final int steps = (dt / (1 / 240)).ceil().clamp(1, 12).toInt();
      final double h = dt / steps;
      for (int i = 0; i < steps; i++) {
        _physics(h);
      }
      if (_allStopped()) {
        _endShot();
      }
      dirty = true;
    }

    if (dirty && mounted) setState(() {});
  }

  bool _allStopped() {
    for (final c in coins) {
      if (c.active && c.vel != Offset.zero) return false;
    }
    if (striker.active && striker.vel != Offset.zero) return false;
    return true;
  }

  void _physics(double h) {
    final all = <Piece>[
      ...coins.where((c) => c.active),
      if (striker.active) striker,
    ];

    for (final p in all) {
      p.pos += p.vel * h;
      p.vel *= exp(-1.6 * h);
      if (p.vel.distance < 6) p.vel = Offset.zero;
    }

    for (final p in all) {
      for (final pk in pockets) {
        if ((p.pos - pk).distance < pocketR - 6) {
          _pocket(p, pk);
          break;
        }
      }
      if (!p.active) continue;

      if (p.pos.dx < p.r) {
        p.pos = Offset(p.r, p.pos.dy);
        p.vel = Offset(-p.vel.dx * wallBounce, p.vel.dy);
      } else if (p.pos.dx > boardSize - p.r) {
        p.pos = Offset(boardSize - p.r, p.pos.dy);
        p.vel = Offset(-p.vel.dx * wallBounce, p.vel.dy);
      }
      if (p.pos.dy < p.r) {
        p.pos = Offset(p.pos.dx, p.r);
        p.vel = Offset(p.vel.dx, -p.vel.dy * wallBounce);
      } else if (p.pos.dy > boardSize - p.r) {
        p.pos = Offset(p.pos.dx, boardSize - p.r);
        p.vel = Offset(p.vel.dx, -p.vel.dy * wallBounce);
      }
    }

    final live = all.where((p) => p.active).toList();
    for (int i = 0; i < live.length; i++) {
      for (int j = i + 1; j < live.length; j++) {
        _collide(live[i], live[j]);
      }
    }
  }

  void _pocket(Piece p, Offset pk) {
    p.active = false;
    p.vel = Offset.zero;
    HapticFeedback.mediumImpact();
    Color c;
    if (p.type == CoinType.striker) {
      strikerPocketedThisShot = true;
      c = const Color(0xFFE74C3C);
    } else {
      pocketedThisShot.add(p.type);
      c = p.type == CoinType.queen ? const Color(0xFFFF6B5A) : gold;
    }
    fxs.add(Fx(pk, c));
  }

  void _collide(Piece a, Piece b) {
    final delta = b.pos - a.pos;
    double d = delta.distance;
    final minD = a.r + b.r;
    if (d >= minD) return;
    Offset nrm;
    if (d < 0.0001) {
      nrm = const Offset(1, 0);
      d = 0.0001;
    } else {
      nrm = delta / d;
    }
    final overlap = minD - d;
    final invA = 1 / a.mass;
    final invB = 1 / b.mass;
    final tot = invA + invB;
    a.pos -= nrm * (overlap * invA / tot);
    b.pos += nrm * (overlap * invB / tot);

    final rel = a.vel - b.vel;
    final vn = rel.dx * nrm.dx + rel.dy * nrm.dy;
    if (vn <= 0) return;
    const e = 0.92;
    final j = (1 + e) * vn / tot;
    a.vel -= nrm * (j * invA);
    b.vel += nrm * (j * invB);
  }

  // ------------------------------------------------------------ shot / turn
  void _shoot(Offset dir, double power) {
    striker.vel = dir * power;
    phase = Phase.moving;
    pocketedThisShot.clear();
    strikerPocketedThisShot = false;
    message = '';
    HapticFeedback.lightImpact();
  }

  bool _teamDone(int team) {
    final t = team == 0 ? CoinType.white : CoinType.black;
    return coins.where((c) => c.type == t).every((c) => !c.active);
  }

  void _endShot() {
    final me = current;
    final myType = typeOf(me);
    bool scored = false;
    final notes = <String>[];

    for (final t in pocketedThisShot) {
      if (t == myType) {
        scored = true;
        notes.add('बढ़िया! coin पॉकेट हुआ');
      } else if (t == CoinType.queen) {
        queenOwner = me;
        scored = true;
        notes.add('Queen पॉकेट! +3');
      } else {
        notes.add('सामने वाली टीम का coin पॉकेट हो गया');
      }
    }

    if (strikerPocketedThisShot) {
      scored = false;
      notes.add('Foul! Striker पॉकेट हो गया');
      final own = coins.where((c) => c.type == myType && !c.active).toList();
      if (own.isNotEmpty) {
        _returnToCentre(own.first);
        notes.add('एक coin वापस रखा गया');
      }
      if (pocketedThisShot.contains(CoinType.queen) && queenOwner == me) {
        final q = coins.firstWhere((c) => c.type == CoinType.queen);
        _returnToCentre(q);
        queenOwner = -1;
      }
    }

    final myTeam = me % 2;
    int? winner;
    if (_teamDone(myTeam)) {
      winner = myTeam;
    } else if (_teamDone(1 - myTeam)) {
      winner = 1 - myTeam;
    }

    if (winner != null) {
      message = notes.join(' • ');
      _gameOver(winner);
      return;
    }

    if (!scored) {
      current = (current + 1) % n;
      _faceCurrent();
    }
    message = notes.join(' • ');
    phase = Phase.placing;
    _prepareStriker();
    _scheduleAi();
  }

  void _returnToCentre(Piece c) {
    for (int k = 0; k < 60; k++) {
      final cand = boardCenter + Offset(cos(k * 2.4), sin(k * 2.4)) * (k * 4.0);
      final free = coins.every(
        (o) => o == c || !o.active || (o.pos - cand).distance >= o.r + c.r + 1,
      );
      if (free) {
        c.pos = cand;
        c.vel = Offset.zero;
        c.active = true;
        return;
      }
    }
    c.pos = boardCenter;
    c.vel = Offset.zero;
    c.active = true;
  }

  // ------------------------------------------------------------------ input
  void _panEnd() {
    if (dragStart == null || dragNow == null) return;
    final screenV = (dragStart! - dragNow!) / _scale;
    final v = rot(screenV, -viewAngle);
    final len = v.distance;
    dragStart = null;
    dragNow = null;
    if (len < 10) {
      setState(() {});
      return;
    }
    if (_strikerBlocked()) {
      setState(() => message = 'Striker किसी coin पर है — slider से हिलाओ');
      return;
    }
    final power = (len / 200).clamp(0.12, 1.0).toDouble() * maxPower;
    setState(() => _shoot(v / len, power));
  }

  // --------------------------------------------------------------------- AI
  void _scheduleAi() {
    if (!isAi(current) || phase != Phase.placing) return;
    final id = _gameId;
    final who = current;
    Future.delayed(const Duration(milliseconds: 1300), () {
      if (!mounted || id != _gameId || phase != Phase.placing || current != who) {
        return;
      }
      final plan = _planAi();
      setState(() {
        strikerX = plan.x;
        _placeStriker();
      });
      Future.delayed(const Duration(milliseconds: 700), () {
        if (!mounted ||
            id != _gameId ||
            phase != Phase.placing ||
            current != who) {
          return;
        }
        setState(() => _shoot(plan.dir, plan.power));
      });
    });
  }

  _AiPlan _planAi() {
    final seat = seatOf(current);
    final myType = typeOf(current);
    final targets = coins
        .where((c) => c.active && (c.type == myType || c.type == CoinType.queen))
        .toList();

    double bestScore = -1e9;
    _AiPlan? best;

    for (double x = 170; x <= 630; x += 20) {
      final sp = localToWorld(seat, Offset(x, bottomY));
      final blocked = coins.any(
        (c) => c.active && (c.pos - sp).distance < c.r + strikerR + 1,
      );
      if (blocked) continue;

      for (final t in targets) {
        for (final pk in pockets) {
          final tp = pk - t.pos;
          final dTP = tp.distance;
          if (dTP < 1) continue;
          final u = tp / dTP;
          final ghost = t.pos - u * (coinR + strikerR);
          if (ghost.dx < strikerR ||
              ghost.dx > boardSize - strikerR ||
              ghost.dy < strikerR ||
              ghost.dy > boardSize - strikerR) {
            continue;
          }
          final aim = ghost - sp;
          final dA = aim.distance;
          if (dA < 1) continue;
          final a = aim / dA;
          final cosA = a.dx * u.dx + a.dy * u.dy;
          if (cosA < 0.35) continue;

          bool clear = true;
          for (final o in coins) {
            if (!o.active || o == t) continue;
            if (distPointSeg(o.pos, sp, ghost) < coinR + strikerR - 2 ||
                distPointSeg(o.pos, t.pos, pk) < 2 * coinR - 2) {
              clear = false;
              break;
            }
          }
          if (!clear) continue;

          final score = cosA * 2 -
              (dA + dTP) / 1600 +
              (t.type == CoinType.queen ? 0.1 : 0);
          if (score > bestScore) {
            bestScore = score;
            final noise = (_rnd.nextDouble() - 0.5) * 0.05;
            final dir = Offset(
              a.dx * cos(noise) - a.dy * sin(noise),
              a.dx * sin(noise) + a.dy * cos(noise),
            );
            final power = (700 + (dA + dTP) * 1.9).clamp(900.0, 2400.0);
            best = _AiPlan(x, dir, power.toDouble());
          }
        }
      }
    }

    if (best != null) return best;

    // Koi seedha shot nahi mila: board ke beech ki taraf maaro.
    final x = 300 + _rnd.nextDouble() * 200;
    final sp = localToWorld(seat, Offset(x, bottomY));
    final toC = boardCenter - sp;
    final base = toC / toC.distance;
    final noise = (_rnd.nextDouble() - 0.5) * 0.5;
    final d = rot(base, noise);
    return _AiPlan(x, d, 1500);
  }

  // ---------------------------------------------------------- rewarded video
  void _watchVideoForCoin() {
    if (phase != Phase.placing || rewardUsed[current]) return;
    _rewarded.show(
      onReward: _giveFreeCoin,
      onUnavailable: () {
        if (mounted) {
          setState(() => message = 'Video अभी तैयार नहीं है, थोड़ी देर बाद कोशिश करो');
        }
      },
    );
  }

  void _giveFreeCoin() {
    if (!mounted || phase != Phase.placing) return;
    final me = current;
    final myType = typeOf(me);
    final own = coins.where((c) => c.type == myType && c.active).toList();
    if (own.isEmpty) return;
    final coin = own[_rnd.nextInt(own.length)];
    coin.active = false;
    coin.vel = Offset.zero;
    rewardUsed[me] = true;
    final allDone =
        coins.where((c) => c.type == myType).every((c) => !c.active);
    setState(() {
      message = '🎁 Video का इनाम: आपका एक coin पॉकेट हो गया!';
      if (allDone) _gameOver(me % 2);
    });
  }

  // --------------------------------------------------------------- game over
  void _gameOver(int winnerTeam) {
    phase = Phase.over;
    final winners = <String>[
      for (int i = 0; i < n; i++)
        if (i % 2 == winnerTeam) mode.names[i],
    ];
    final allAi = [
      for (int i = 0; i < n; i++)
        if (i % 2 == winnerTeam) i,
    ].every(isAi);
    final title = allAi ? 'Computer जीत गया' : '🎉 ${winners.join(' + ')} जीत गए!';

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF3A2514),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: const BorderSide(color: goldDeep, width: 1.5),
          ),
          title: Text(title, style: const TextStyle(color: gold)),
          content: const Text('खेल खत्म हुआ। दोबारा खेलोगे?'),
          actions: [
            TextButton(
              onPressed: () {
                Navigator.pop(ctx);
                _interstitial.show(onDone: () {
                  if (mounted) Navigator.of(context).pop();
                });
              },
              child: const Text('Menu'),
            ),
            FilledButton(
              onPressed: () {
                Navigator.pop(ctx);
                _interstitial.show(onDone: () {
                  if (mounted) setState(_newGame);
                });
              },
              child: const Text('फिर खेलो'),
            ),
          ],
        ),
      );
    });
  }

  // ------------------------------------------------------------------- UI
  Widget _chip(int i) {
    final active = i == current && phase != Phase.over;
    final white = i % 2 == 0;
    return Expanded(
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 250),
        margin: const EdgeInsets.symmetric(horizontal: 3),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          gradient: active
              ? const LinearGradient(
                  colors: [Color(0xFFB07A3A), Color(0xFF7A4B22)],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                )
              : null,
          color: active ? null : Colors.black.withAlpha(70),
          border: Border.all(
            color: active ? gold : Colors.white24,
            width: active ? 2 : 1,
          ),
          boxShadow: active
              ? [BoxShadow(color: gold.withAlpha(90), blurRadius: 10)]
              : null,
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 16,
              height: 16,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: white ? const Color(0xFFF7F1E3) : const Color(0xFF222222),
                border: Border.all(
                  color: white ? const Color(0xFFB9A98A) : Colors.white54,
                  width: 1.5,
                ),
              ),
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                mode.names[i],
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: n > 2 ? 11 : 13,
                  fontWeight: active ? FontWeight.bold : FontWeight.normal,
                  color: active ? Colors.white : Colors.white70,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final canShoot = phase == Phase.placing && !isAi(current) && !_rotating;
    final whiteOut = _outCount(CoinType.white);
    final blackOut = _outCount(CoinType.black);

    String status;
    if (phase == Phase.moving) {
      status = ' ';
    } else if (phase == Phase.over) {
      status = 'खेल खत्म';
    } else if (isAi(current)) {
      status = '${mode.names[current]} सोच रहा है…';
    } else {
      status = '${mode.names[current]} की बारी';
    }

    Offset? aimDir;
    double aimPower = 0;
    if (dragStart != null && dragNow != null) {
      final v = rot((dragStart! - dragNow!) / _scale, -viewAngle);
      final len = v.distance;
      if (len > 6) {
        aimDir = v / len;
        aimPower = (len / 200).clamp(0.0, 1.0).toDouble();
      }
    }

    final queenText = queenOwner >= 0 ? '   👑 Queen: ${mode.names[queenOwner]}' : '';

    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: RadialGradient(
            center: Alignment(0, -0.2),
            radius: 1.1,
            colors: [Color(0xFF4A2F18), Color(0xFF241509), Color(0xFF120A05)],
            stops: [0.0, 0.65, 1.0],
          ),
        ),
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(2, 4, 2, 0),
                child: Row(
                  children: [
                    IconButton(
                      icon: const Icon(Icons.arrow_back_rounded),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                    Expanded(
                      child: Row(children: [for (int i = 0; i < n; i++) _chip(i)]),
                    ),
                    IconButton(
                      icon: const Icon(Icons.refresh_rounded),
                      onPressed: () => setState(_newGame),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  status,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.bold,
                    color: gold,
                  ),
                ),
              ),
              Text(
                'White $whiteOut/9   •   Black $blackOut/9$queenText',
                style: const TextStyle(fontSize: 12, color: Colors.white70),
              ),
              SizedBox(
                height: 20,
                child: Text(
                  message,
                  style: const TextStyle(fontSize: 12, color: Colors.white60),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Expanded(
                child: LayoutBuilder(
                  builder: (ctx, c) {
                    final side = min(c.maxWidth, c.maxHeight);
                    _scale = side / totalSize;
                    return Center(
                      child: SizedBox(
                        width: side,
                        height: side,
                        child: GestureDetector(
                          onPanStart: canShoot
                              ? (d) => setState(() {
                                    dragStart = d.localPosition;
                                    dragNow = d.localPosition;
                                  })
                              : null,
                          onPanUpdate: canShoot
                              ? (d) => setState(() {
                                    dragNow = d.localPosition;
                                  })
                              : null,
                          onPanEnd: canShoot ? (_) => _panEnd() : null,
                          onPanCancel: canShoot
                              ? () => setState(() {
                                    dragStart = null;
                                    dragNow = null;
                                  })
                              : null,
                          child: CustomPaint(
                            size: Size(side, side),
                            painter: BoardPainter(
                              coins: coins,
                              striker: striker,
                              aimDir: aimDir,
                              aimPower: aimPower,
                              angle: viewAngle,
                              activeSeat: (phase == Phase.over)
                                  ? -1
                                  : seatOf(current),
                              strikerGlow: phase == Phase.placing,
                              fxs: fxs,
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Column(
                  children: [
                    SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        activeTrackColor: goldDeep,
                        inactiveTrackColor: Colors.white24,
                        thumbColor: gold,
                        overlayColor: gold.withAlpha(50),
                      ),
                      child: Slider(
                        min: baseMinX,
                        max: baseMaxX,
                        value: strikerX.clamp(baseMinX, baseMaxX).toDouble(),
                        onChanged: canShoot
                            ? (v) => setState(() {
                                  strikerX = v;
                                  _placeStriker();
                                })
                            : null,
                      ),
                    ),
                    Text(
                      canShoot
                          ? 'Slider से striker रखो → फिर board पर पीछे खींचकर छोड़ो'
                          : ' ',
                      style: const TextStyle(fontSize: 12, color: Colors.white60),
                    ),
                    TextButton.icon(
                      onPressed: (canShoot && !rewardUsed[current])
                          ? _watchVideoForCoin
                          : null,
                      icon: const Icon(Icons.card_giftcard, size: 18),
                      label: const Text('Video देखो → 1 coin फ्री'),
                    ),
                  ],
                ),
              ),
              const BannerAdWidget(),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Painter
// ---------------------------------------------------------------------------
class BoardPainter extends CustomPainter {
  final List<Piece> coins;
  final Piece? striker;
  final Offset? aimDir;
  final double aimPower;
  final double angle;
  final int activeSeat;
  final bool strikerGlow;
  final List<Fx> fxs;

  BoardPainter({
    required this.coins,
    required this.striker,
    this.aimDir,
    this.aimPower = 0,
    this.angle = 0,
    this.activeSeat = -1,
    this.strikerGlow = false,
    this.fxs = const [],
  });

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / totalSize;
    canvas.scale(s);

    // Poora board ghumta hai (khiladi ki taraf).
    canvas.translate(totalSize / 2, totalSize / 2);
    canvas.rotate(angle);
    canvas.translate(-totalSize / 2, -totalSize / 2);

    // Wooden frame (parchhai + gradient + lakdi ki lakeeren)
    final frameRect = RRect.fromRectAndRadius(
      const Rect.fromLTWH(0, 0, totalSize, totalSize),
      const Radius.circular(34),
    );
    canvas.drawRRect(
      frameRect.shift(const Offset(0, 12)),
      Paint()
        ..color = Colors.black.withAlpha(120)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 18),
    );
    canvas.drawRRect(
      frameRect,
      Paint()
        ..shader = ui.Gradient.linear(
          const Offset(0, 0),
          const Offset(totalSize, totalSize),
          const [Color(0xFF9A6634), Color(0xFF5E3918), Color(0xFF86552A)],
          const [0.0, 0.5, 1.0],
        ),
    );
    canvas.save();
    canvas.clipRRect(frameRect);
    for (int i = 0; i < 44; i++) {
      final y = i * 20.0 + (i.isEven ? 3 : 0);
      canvas.drawLine(
        Offset(0, y),
        Offset(totalSize, y + 6 * sin(i.toDouble())),
        Paint()
          ..strokeWidth = 1.3
          ..color = const Color(0xFF3A210B).withAlpha(i % 3 == 0 ? 45 : 24),
      );
    }
    canvas.restore();
    canvas.drawRRect(
      frameRect.deflate(5),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..color = const Color(0xFFD9A441).withAlpha(120),
    );

    canvas.translate(frameSize, frameSize);

    // Playing surface
    const surface = Rect.fromLTWH(0, 0, boardSize, boardSize);
    canvas.drawRect(
      surface,
      Paint()
        ..shader = ui.Gradient.radial(
          boardCenter,
          560,
          const [Color(0xFFF8E0A8), Color(0xFFEBC77E), Color(0xFFD9A95B)],
          const [0.0, 0.6, 1.0],
        ),
    );
    canvas.drawRect(
      surface,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6
        ..color = const Color(0xFF4A2D12),
    );

    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5
      ..color = const Color(0xFF5A3A1A);
    final thin = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = const Color(0xFF8A4B2A).withAlpha(150);

    // Sajaavat: kone ke teer + ghere
    canvas.save();
    canvas.clipRect(surface);
    for (final p in pockets) {
      final d = boardCenter - p;
      final u = d / d.distance;
      canvas.drawLine(p + u * 78, p + u * 160, thin);
      canvas.drawCircle(p + u * 172, 11, thin);
      canvas.drawCircle(p, 62, thin);
    }
    canvas.restore();

    // Active khiladi ki baseline ka glow
    if (activeSeat >= 0) {
      final a = localToWorld(activeSeat, const Offset(baseMinX, bottomY));
      final b = localToWorld(activeSeat, const Offset(baseMaxX, bottomY));
      canvas.drawLine(
        a,
        b,
        Paint()
          ..strokeWidth = 12
          ..strokeCap = StrokeCap.round
          ..color = goldDeep.withAlpha(140)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7),
      );
    }

    // Baselines (4 sides) + end circles
    const lo = topY;
    const hi = bottomY;
    canvas.drawLine(const Offset(baseMinX, lo), const Offset(baseMaxX, lo), line);
    canvas.drawLine(const Offset(baseMinX, hi), const Offset(baseMaxX, hi), line);
    canvas.drawLine(const Offset(lo, baseMinX), const Offset(lo, baseMaxX), line);
    canvas.drawLine(const Offset(hi, baseMinX), const Offset(hi, baseMaxX), line);
    final dot = Paint()..color = const Color(0xFFB03A2E);
    for (final y in [lo, hi]) {
      for (final x in [baseMinX, baseMaxX]) {
        canvas.drawCircle(Offset(x, y), 17, dot);
        canvas.drawCircle(Offset(x, y), 17, line);
        canvas.drawCircle(Offset(y, x), 17, dot);
        canvas.drawCircle(Offset(y, x), 17, line);
      }
    }

    // Centre design
    canvas.drawCircle(boardCenter, 95, line);
    canvas.drawCircle(boardCenter, 82, thin);
    for (int i = 0; i < 16; i++) {
      final a = i * pi / 8;
      final dir = Offset(cos(a), sin(a));
      canvas.drawLine(boardCenter + dir * 98, boardCenter + dir * 118, thin);
    }
    canvas.drawCircle(
      boardCenter,
      22,
      Paint()..color = const Color(0xFFC0392B).withAlpha(55),
    );
    canvas.drawCircle(boardCenter, 22, line);

    // Pockets
    for (final p in pockets) {
      canvas.drawCircle(
        p,
        pocketR,
        Paint()
          ..shader = ui.Gradient.radial(
            p,
            pocketR,
            const [Color(0xFF000000), Color(0xFF1B1209)],
            const [0.5, 1.0],
          ),
      );
      canvas.drawCircle(
        p,
        pocketR,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 5
          ..color = const Color(0xFF6B4423),
      );
    }

    // Aim guide (dotted line)
    final st = striker;
    if (aimDir != null && st != null && st.active) {
      final guide = Paint()
        ..strokeWidth = 3.5
        ..strokeCap = StrokeCap.round
        ..color = Colors.white.withAlpha(220);
      final total = 80 + 320 * aimPower;
      for (double t = 0; t < total; t += 22) {
        canvas.drawLine(
          st.pos + aimDir! * (t + 26),
          st.pos + aimDir! * (min(t + 26 + 11, total + 26)),
          guide,
        );
      }
      canvas.drawCircle(
        st.pos + aimDir! * (total + 30),
        6,
        Paint()..color = Colors.white.withAlpha(220),
      );
      final pull = Paint()
        ..strokeWidth = 6
        ..strokeCap = StrokeCap.round
        ..color = Color.lerp(Colors.yellow, Colors.red, aimPower)!;
      canvas.drawLine(
        st.pos,
        st.pos - aimDir! * (20 + 90 * aimPower),
        pull,
      );
    }

    // Coins + striker
    for (final p in coins) {
      if (p.active) _drawPiece(canvas, p, false);
    }
    if (st != null && st.active) _drawPiece(canvas, st, strikerGlow);

    // Pocket hone par chamak
    for (final f in fxs) {
      final t = (f.age / 0.7).clamp(0.0, 1.0).toDouble();
      canvas.drawCircle(
        f.pos,
        pocketR + 70 * t,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 7 * (1 - t) + 1
          ..color = f.color.withAlpha((230 * (1 - t)).toInt()),
      );
    }
  }

  void _drawPiece(Canvas canvas, Piece p, bool glow) {
    // Roshni hamesha screen ke upar-baayen se aati hai
    final light = rot(const Offset(-1, -1), -angle) * (p.r * 0.35);

    if (glow) {
      canvas.drawCircle(
        p.pos,
        p.r + 9,
        Paint()
          ..color = goldDeep.withAlpha(150)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
      );
    }
    canvas.drawCircle(
      p.pos - light * 0.9,
      p.r,
      Paint()
        ..color = Colors.black.withAlpha(95)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.5),
    );

    Color hi;
    Color fill;
    Color edge;
    switch (p.type) {
      case CoinType.white:
        hi = const Color(0xFFFFFFFF);
        fill = const Color(0xFFF1E6CB);
        edge = const Color(0xFFC9B58C);
        break;
      case CoinType.black:
        hi = const Color(0xFF727272);
        fill = const Color(0xFF2A2A2A);
        edge = const Color(0xFF0B0B0B);
        break;
      case CoinType.queen:
        hi = const Color(0xFFFF7A6B);
        fill = const Color(0xFFD0382A);
        edge = const Color(0xFF7B1D14);
        break;
      case CoinType.striker:
        hi = const Color(0xFFB5DAFF);
        fill = const Color(0xFF2E86DE);
        edge = const Color(0xFF163F7A);
        break;
    }

    canvas.drawCircle(
      p.pos,
      p.r,
      Paint()
        ..shader = ui.Gradient.radial(
          p.pos + light,
          p.r * 1.6,
          [hi, fill, edge],
          const [0.0, 0.55, 1.0],
        ),
    );
    final groove = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..color = edge.withAlpha(190);
    canvas.drawCircle(p.pos, p.r, groove);
    canvas.drawCircle(p.pos, p.r * 0.64, groove);
    if (p.type != CoinType.striker) {
      canvas.drawCircle(p.pos, p.r * 0.3, groove);
    } else {
      canvas.drawCircle(
        p.pos,
        p.r * 0.3,
        Paint()..color = Colors.white.withAlpha(200),
      );
    }
    // Chamak ka chhota nishaan
    canvas.drawCircle(
      p.pos + light * 1.5,
      p.r * 0.13,
      Paint()..color = Colors.white.withAlpha(150),
    );
  }

  @override
  bool shouldRepaint(covariant BoardPainter oldDelegate) => true;
}
