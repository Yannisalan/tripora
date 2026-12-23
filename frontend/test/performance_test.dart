import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:frontend/core/auth/token_store.dart';
import 'package:frontend/core/images/photo_provider_io.dart';
import 'package:frontend/core/l10n/app_localizations.dart';
import 'package:frontend/core/network/shared_client.dart';
import 'package:frontend/core/preferences/app_preferences.dart';
import 'package:frontend/core/theme/app_theme.dart';
import 'package:frontend/data/destinations.dart';
import 'package:frontend/screens/expenses/expense_tracker_screen.dart';
import 'package:frontend/screens/explore/explore_screen.dart';
import 'package:frontend/screens/main_shell.dart';
import 'package:frontend/screens/profile/profile_screen.dart';
import 'package:frontend/screens/trip_details.dart';
import 'package:frontend/screens/trips/trips_screen.dart';
import 'package:frontend/services/rates_service.dart';
import 'package:frontend/services/trip_service.dart';
import 'package:frontend/widgets/destination_card.dart';
import 'package:frontend/widgets/destination_image.dart';
import 'package:frontend/widgets/shimmer_loader.dart';

import 'support/probe_harness.dart';

/// Loading, image and optimistic-update behaviour. Mocked backend only.
void main() {
  String en(String key) => AppLocalizations.resolve(key, 'en');

  http.Response reply(Object body, [int status = 200]) => http.Response(
        jsonEncode(body),
        status,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );

  Future<http.Response> forward(http.Request request) async {
    final copy = http.Request(request.method, request.url)
      ..headers.addAll(request.headers)
      ..bodyBytes = request.bodyBytes;
    return http.Response.fromStream(await fakeBackend().send(copy));
  }

  Future<void> signIn() async {
    SharedPreferences.setMockInitialValues({'preferred_language': 'en'});
    TokenStore.debugForceSecureStorage = false;
    TokenStore.instance.resetForTesting();
    await TokenStore.instance
        .saveSession(accessToken: 'token', refreshToken: 'refresh');
    await AppPreferences.instance.load();
    await AppPreferences.instance.setLanguage('en');
    await AppPreferences.instance.setCurrency('USD');
  }

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    TripService.isOffline = false;
    MainShell.currentIndex.value = 0;
    await signIn();
  });
  tearDown(() {
    TokenStore.debugForceSecureStorage = null;
    TokenStore.instance.resetForTesting();
    MainShell.currentIndex.value = 0;
  });

  Future<void> pumpScreen(WidgetTester tester, Widget screen,
      {Size size = const Size(500, 1800)}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.lightTheme,
      home: Material(child: screen),
    ));
    await settle(tester);
  }

  // ------------------------------------------------------------------
  // Images
  // ------------------------------------------------------------------

  group('destination photos', () {
    test('decode width follows the box and the screen density', () {
      int width(double w, double h, double ratio, [int limit = 960]) =>
          DestinationImage.decodeWidthFor(Size(w, h), ratio, limit);
      expect(width(300, 200, 1), 500);
      expect(width(150, 100, 1), 250);
      expect(width(358, 200, 3), 960);
      expect(width(100, 400, 1), 750, reason: 'tall box: height decides');
      expect(width(1400, 500, 1, 1600), 1600);
      expect(width(double.infinity, double.infinity, 1), 960);
    });

    test('a small box uses the smaller Wikimedia rendition only', () {
      const photo = 'https://upload.wikimedia.org/a/b.jpg/960px-b.jpg';
      expect(DestinationImage.sourceFor(photo, 500),
          'https://upload.wikimedia.org/a/b.jpg/500px-b.jpg');
      expect(DestinationImage.sourceFor(photo, 750), photo);
      const other = 'https://example.com/960px-b.jpg';
      expect(DestinationImage.sourceFor(other, 250), other);
    });

    testWidgets('nothing loads in a hidden tab; a shown photo stays',
        (tester) async {
      Widget stack(int index) => MaterialApp(
            theme: AppTheme.lightTheme,
            home: IndexedStack(index: index, children: const [
              SizedBox(),
              SizedBox(
                width: 300,
                height: 200,
                child: DestinationImage(url: 'https://example.invalid/a.jpg'),
              ),
            ]),
          );
      final image = find.byType(Image, skipOffstage: false);
      await tester.pumpWidget(stack(0));
      expect(image, findsNothing);
      await tester.pumpWidget(stack(1));
      expect(image, findsOneWidget);
      await tester.pumpWidget(stack(0));
      expect(image, findsOneWidget);
    });

    test('a photo is downloaded once, and a failure is not kept', () async {
      final folder = await Directory.systemTemp.createTemp('photos');
      addTearDown(() {
        DiskCachedPhoto.debugDownload = null;
        return folder.delete(recursive: true);
      });
      var downloads = 0;
      var fail = true;
      DiskCachedPhoto.debugDownload = (url) async {
        downloads++;
        if (fail) throw const SocketException('down');
        return Uint8List.fromList([1, 2, 3]);
      };
      const photo = DiskCachedPhoto('https://example.com/a.jpg');
      final file = File('${folder.path}/sub/a');

      await expectLater(photo.readBytes(file), throwsA(anything));
      expect(file.existsSync(), isFalse);

      fail = false;
      expect(await photo.readBytes(file), [1, 2, 3]);
      for (var i = 0; i < 50 && !file.existsSync(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(await photo.readBytes(file), [1, 2, 3]);
      expect(downloads, 2);

      // Without a cache folder the photo still loads.
      expect(await photo.readBytes(null), [1, 2, 3]);
    });
  });

  testWidgets('Explore builds only the cards near the screen', (tester) async {
    await pumpScreen(tester, const ExploreScreen(),
        size: const Size(390, 844));
    final cards = find.byType(DestinationCard, skipOffstage: false);
    expect(cards.evaluate().length, lessThan(8));
    expect(destinations.length, greaterThan(20));

    await tester.scrollUntilVisible(
      find.text(destinations.last.city),
      600,
      scrollable: find.byType(Scrollable).first,
      maxScrolls: 100,
    );
    expect(find.text(destinations.last.city), findsOneWidget);
    expect(cards.evaluate().length, lessThan(8));
  });

  // ------------------------------------------------------------------
  // Start-up requests
  // ------------------------------------------------------------------

  testWidgets('the account is requested when Profile is first opened',
      (tester) async {
    var accountRequests = 0;
    await http.runWithClient(() async {
      addTearDown(tester.view.reset);
      // Phone layout: the desktop sidebar shows the account itself.
      await pumpShell(tester, const Size(390, 844));
      expect(AppPreferences.instance.loadedFromStorage, isTrue);
      expect(accountRequests, 0);
      MainShell.currentIndex.value = 4;
      await settle(tester);
      MainShell.currentIndex.value = 0;
      await settle(tester);
      MainShell.currentIndex.value = 4;
      await settle(tester);
      expect(accountRequests, 1);
    }, () => MockClient((request) {
          if (request.url.path == '/api/auth/me') accountRequests++;
          return forward(request);
        }));
  });

  test('one client is kept per zone', () {
    expect(identical(sharedHttpClient(), sharedHttpClient()), isTrue);
    final mock = MockClient((_) async => http.Response('', 200));
    http.runWithClient(
        () => expect(sharedHttpClient(), same(mock)), () => mock);
  });

  test('rates: concurrent callers share a request; no change, no rebuild',
      () async {
    var requests = 0;
    await http.runWithClient(() async {
      final tables = await Future.wait([
        RatesService.fetchUsdRates(force: true),
        RatesService.fetchUsdRates(force: false),
      ]);
      expect(tables, hasLength(2));
      await AppPreferences.instance.ensureRates();
      final before = requests;
      var notified = 0;
      void listener() => notified++;
      AppPreferences.instance.addListener(listener);
      await AppPreferences.instance.ensureRates();
      AppPreferences.instance.removeListener(listener);
      expect(notified, 0);
      expect(requests, before);
      expect(requests, 1);
    }, () => MockClient((_) async {
          requests++;
          return reply({'rates': {'USD': 1, 'EUR': 0.9}});
        }));
  });

  // ------------------------------------------------------------------
  // Trips
  // ------------------------------------------------------------------

  group('My Trips', () {
    late List<Map<String, dynamic>> server;
    late Map<int, Completer<http.Response>> deletes;
    Completer<void>? listGate;
    var listStatus = 200;

    Map<String, dynamic> trip(int id, String city) => {
          ...sampleTripJson,
          'id': id,
          'destination': city,
          'itinerary': <Object>[],
        };

    http.Client client() => MockClient((request) async {
          final path = request.url.path;
          if (request.method == 'DELETE') {
            final id = int.parse(path.split('/').last);
            return (deletes[id] = Completer<http.Response>()).future;
          }
          if (path == '/api/trips') {
            final body = {'success': true, 'trips': List.of(server)};
            await listGate?.future;
            return listStatus == 200
                ? reply(body)
                : reply({'message': 'boom'}, listStatus);
          }
          return http.Response('{}', 404);
        });

    setUp(() {
      server = [trip(1, 'Oslo'), trip(2, 'Lima'), trip(3, 'Cairo')];
      deletes = {};
      listGate = null;
      listStatus = 200;
    });

    Finder card(String city) => find.textContaining(city);

    Future<void> delete(WidgetTester tester, int position) async {
      await tester.tap(find.byIcon(Icons.more_horiz_rounded).at(position));
      await settle(tester);
      await tester.tap(find.text(en('trips.delete')).last);
      await settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, en('trips.delete')));
      await settle(tester);
    }

    testWidgets('a deleted trip leaves at once and stays away', (tester) async {
      await http.runWithClient(() async {
        await pumpScreen(tester, const TripsScreen());
        await delete(tester, 1);
        expect(card('Lima'), findsNothing);
        expect(deletes.keys, [2]);

        // A list loaded before the backend finished must not bring it back.
        await TripService().getTrips();
        TripService.tripsResync.value++;
        await settle(tester);
        expect(card('Lima'), findsNothing);

        server.removeWhere((t) => t['id'] == 2);
        deletes[2]!.complete(reply({'success': true}));
        await settle(tester);
        expect(card('Lima'), findsNothing);
        expect(card('Oslo'), findsOneWidget);
      }, client);
    });

    testWidgets('a refused deletion puts the trip back in place',
        (tester) async {
      await http.runWithClient(() async {
        await pumpScreen(tester, const TripsScreen());
        listStatus = 500; // the follow-up refresh cannot help
        await delete(tester, 1);
        deletes[2]!.complete(reply({'message': 'Nope.'}, 500));
        await settle(tester);

        expect(find.text('Nope.'), findsOneWidget);
        final tops = [
          for (final city in ['Oslo', 'Lima', 'Cairo'])
            tester.getTopLeft(card(city).first).dy,
        ];
        expect(tops, orderedEquals([...tops]..sort()));
      }, client);
    });

    testWidgets('two quick deletions: only the refused one returns',
        (tester) async {
      await http.runWithClient(() async {
        await pumpScreen(tester, const TripsScreen());
        await delete(tester, 0);
        await delete(tester, 0);
        expect(deletes.keys, [1, 2]);
        expect(card('Cairo'), findsOneWidget);

        deletes[2]!.complete(reply({'message': 'Nope.'}, 500));
        await settle(tester);
        expect(card('Oslo'), findsNothing);
        expect(card('Lima'), findsOneWidget);

        server.removeWhere((t) => t['id'] == 1);
        deletes[1]!.complete(reply({'success': true}));
        await settle(tester);
        expect(card('Oslo'), findsNothing);
        expect(card('Lima'), findsOneWidget);
      }, client);
    });

    testWidgets('saved trips show at once, then the backend\'s answer',
        (tester) async {
      await http.runWithClient(() async {
        await TripService().getTrips();
        await settle(tester);
        server = [trip(1, 'Quito')];
        listGate = Completer<void>();
        await pumpScreen(tester, const TripsScreen());
        expect(find.byType(TripsScreenShimmer), findsNothing);
        expect(card('Oslo'), findsOneWidget);

        listGate!.complete();
        await settle(tester);
        expect(card('Oslo'), findsNothing);
        expect(card('Quito'), findsOneWidget);
      }, client);
    });

    testWidgets('a server error still replaces saved trips with the error',
        (tester) async {
      await http.runWithClient(() async {
        await TripService().getTrips();
        await settle(tester);
        listStatus = 500;
        await pumpScreen(tester, const TripsScreen());
        expect(find.text(en('trips.loadError')), findsOneWidget);
        expect(card('Oslo'), findsNothing);
      }, client);
    });

    test('the next session never sees the last one\'s saved trips', () async {
      await http.runWithClient(() async {
        await TripService().getTrips();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(await TripService().cachedTrips(), hasLength(3));

        final late = TripService().cachedTrips();
        final clearing = TripService.clearOfflineCache();
        expect(await late, isEmpty);
        await clearing;
        expect(await TripService().cachedTrips(), isEmpty);
      }, client);
    });
  });

  testWidgets('editing a trip keeps its expense budget', (tester) async {
    Map<String, dynamic>? sent;
    await http.runWithClient(() async {
      await pumpScreen(tester, TripDetailsScreen(trip: sampleTrip()),
          size: const Size(1440, 900));
      await tester.pump(const Duration(milliseconds: 600));
      await tester.tap(find.byKey(const Key('trip-action-edit')));
      await settle(tester);
      final save = find.byKey(const Key('edit-trip-save'));
      await tester.ensureVisible(save);
      await settle(tester);
      await tester.tap(save);
      await settle(tester);
      expect(sent?['budgetAmount'], 2400);
      expect(sent?['budgetCurrency'], 'EUR');
      expect(sent?['budgetChanged'], false);
    }, () => MockClient((request) async {
          if (request.method == 'PATCH') {
            sent = jsonDecode(request.body) as Map<String, dynamic>;
            return reply({'success': true, 'trip': sampleTripJson});
          }
          return forward(request);
        }));
  });

  group('a budget changed in the expense tracker', () {
    late List<Map<String, dynamic>> patches;
    late List<Completer<http.Response>> answers;
    late int tripLoads;

    http.Client client() => MockClient((request) async {
          if (request.method == 'PATCH') {
            patches.add(jsonDecode(request.body) as Map<String, dynamic>);
            answers.add(Completer<http.Response>());
            return answers.last.future;
          }
          if (request.url.path == '/api/trips/42') tripLoads++;
          return forward(request);
        });

    /// Trip Details, open the tracker, save a budget of 3000, go back while
    /// the save is still running.
    Future<void> changeBudgetAndReturn(WidgetTester tester) async {
      patches = [];
      answers = [];
      tripLoads = 0;
      await pumpScreen(tester, TripDetailsScreen(trip: sampleTrip()),
          size: const Size(1440, 1600));
      await tester.pump(const Duration(milliseconds: 600));
      await tester.tap(find.text(en('details.expenses')).first);
      await tester.pump(const Duration(seconds: 1));
      await settle(tester);
      expect(find.byType(ExpenseTrackerScreen), findsOneWidget);
      await tester.tap(find.byIcon(Icons.savings_outlined).first);
      await settle(tester);
      await tester.enterText(find.byType(TextFormField), '3000');
      await tester.tap(find.text(en('expense.saveBudget')).last);
      await settle(tester);
      await tester.pageBack();
      await tester.pump(const Duration(seconds: 1));
      await settle(tester);
      expect(find.byType(ExpenseTrackerScreen), findsNothing);
    }

    IconButton editButton(WidgetTester tester) => tester
        .widget<IconButton>(find.byKey(const Key('trip-action-edit')));

    testWidgets('is what a later trip edit sends', (tester) async {
      await http.runWithClient(() async {
        await changeBudgetAndReturn(tester);
        expect(patches.single['budgetAmount'], 3000);
        expect(patches.single['budgetCurrency'], 'EUR');
        expect(patches.single['budgetChanged'], true);
        // Both saves send the whole trip, so they never overlap.
        expect(editButton(tester).onPressed, isNull);

        answers[0].complete(reply({
          'success': true,
          'trip': {...sampleTripJson, 'budgetAmount': 3000},
        }));
        await settle(tester);
        expect(editButton(tester).onPressed, isNotNull);
        await tester.tap(find.byKey(const Key('trip-action-edit')));
        await settle(tester);
        final save = find.byKey(const Key('edit-trip-save'));
        await tester.ensureVisible(save);
        await settle(tester);
        await tester.tap(save);
        await settle(tester);
        expect(patches[1]['budgetAmount'], 3000);
        expect(patches[1]['budgetCurrency'], 'EUR');
        expect(patches[1]['budgetChanged'], false);
        answers[1].complete(reply({'success': true, 'trip': sampleTripJson}));
        await settle(tester);
      }, client);
    });

    testWidgets('is read again from the backend when saving failed',
        (tester) async {
      await http.runWithClient(() async {
        await changeBudgetAndReturn(tester);
        final before = tripLoads;
        answers[0].completeError(http.ClientException('lost'));
        await settle(tester);
        expect(tripLoads, before + 1);
        expect(editButton(tester).onPressed, isNotNull);
        expect(find.byType(SnackBar), findsOneWidget);
      }, client);
    });
  });

  // ------------------------------------------------------------------
  // Expenses
  // ------------------------------------------------------------------

  group('expenses', () {
    late List<Map<String, dynamic>> server;
    late List<String> writes;
    late Completer<http.Response> answer;
    late int lists;
    Completer<void>? listGate;

    Map<String, dynamic> expense(int id, String text, String date) => {
          'id': id,
          'tripId': 42,
          'amount': 10,
          'currency': 'USD',
          'category': 'food',
          'description': text,
          'date': date,
          'paymentMethod': 'card',
          'createdAt': '2027-03-1${id}T10:00:00Z',
        };

    http.Client client() => MockClient((request) async {
          if (request.method == 'GET' &&
              request.url.path.endsWith('/expenses')) {
            lists++;
            final body = {
              'budgetAmount': 2400,
              'budgetCurrency': 'USD',
              'budgetCurrencyKnown': true,
              'expenses': List.of(server),
            };
            await listGate?.future;
            return reply(body);
          }
          if (request.method != 'GET') {
            writes.add('${request.method} ${request.url.path}');
            answer = Completer<http.Response>();
            return answer.future;
          }
          return http.Response('{}', 404);
        });

    setUp(() {
      server = [
        expense(2, 'Second', '2027-03-12'),
        expense(1, 'First', '2027-03-11'),
      ];
      writes = [];
      lists = 0;
      listGate = null;
    });

    Future<void> open(WidgetTester tester) =>
        pumpScreen(tester, ExpenseTrackerScreen(trip: sampleTrip()));

    Future<void> submitForm(WidgetTester tester, String label,
        {String? amount, String? text}) async {
      final fields = find.byType(TextFormField);
      if (amount != null) await tester.enterText(fields.at(0), amount);
      if (text != null) await tester.enterText(fields.at(1), text);
      await tester.tap(find.text(label).last);
      await settle(tester);
    }

    Future<void> add(WidgetTester tester, String text) async {
      await tester.tap(find.byType(FloatingActionButton));
      await settle(tester);
      await submitForm(tester, en('expense.add'), amount: '25', text: text);
    }

    testWidgets('adding shows the expense before the backend answers',
        (tester) async {
      await http.runWithClient(() async {
        await open(tester);
        await add(tester, 'Taxi');
        expect(find.text('Taxi'), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(writes, ['POST /api/trips/42/expenses']);

        // Unconfirmed: it has no id yet, so it cannot be opened or deleted.
        await tester.tap(find.text('Taxi'));
        await settle(tester);
        expect(find.text(en('expense.edit')), findsNothing);

        answer.complete(reply(
            {'expense': expense(3, 'Taxi', DateTime.now().toIso8601String())},
            201));
        await settle(tester);
        expect(find.text('Taxi'), findsOneWidget);
        expect(lists, 1, reason: 'no reload needed');
      }, client);
    });

    testWidgets('a refused addition disappears with a message',
        (tester) async {
      await http.runWithClient(() async {
        await open(tester);
        await add(tester, 'Taxi');
        answer.complete(reply({'message': 'Refused.'}, 400));
        await settle(tester);
        expect(find.text('Taxi'), findsNothing);
        expect(find.text('Refused.'), findsOneWidget);
        expect(find.text('Second'), findsOneWidget);
      }, client);
    });

    testWidgets('a lost answer is settled by reading the list again',
        (tester) async {
      await http.runWithClient(() async {
        await open(tester);
        await add(tester, 'Taxi');
        server = [expense(3, 'Taxi', '2027-03-13'), ...server];
        answer.completeError(http.ClientException('lost'));
        await settle(tester);
        expect(lists, 2);
        expect(find.text('Taxi'), findsOneWidget);
      }, client);
    });

    testWidgets('a refused edit restores the old values', (tester) async {
      await http.runWithClient(() async {
        await open(tester);
        await tester.tap(find.text('First'));
        await settle(tester);
        await submitForm(tester, en('common.save'), text: 'Changed');
        expect(find.text('Changed'), findsOneWidget);
        expect(find.text('First'), findsNothing);

        answer.complete(reply({'message': 'Refused.'}, 400));
        await settle(tester);
        expect(find.text('Changed'), findsNothing);
        expect(find.text('First'), findsOneWidget);
      }, client);
    });

    testWidgets('a refused deletion restores the expense in its place',
        (tester) async {
      await http.runWithClient(() async {
        await open(tester);
        await tester.tap(find.byIcon(Icons.delete_outline).first);
        await settle(tester);
        await tester.tap(find.text(en('common.delete')));
        await settle(tester);
        expect(find.text('Second'), findsNothing);
        expect(writes, ['DELETE /api/expenses/2']);

        answer.complete(reply({'message': 'Refused.'}, 500));
        await settle(tester);
        expect(
          tester.getTopLeft(find.text('Second')).dy,
          lessThan(tester.getTopLeft(find.text('First')).dy),
        );
      }, client);
    });

    testWidgets('a failure after leaving the screen is still reported',
        (tester) async {
      await http.runWithClient(() async {
        await pumpScreen(
          tester,
          // A Scaffold, like Trip Details: messages are shown inside one.
          Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => ExpenseTrackerScreen(trip: sampleTrip()),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pump(const Duration(seconds: 1));
        await settle(tester);
        await add(tester, 'Taxi');
        await tester.pageBack();
        await tester.pump(const Duration(seconds: 1));
        await settle(tester);
        expect(find.byType(ExpenseTrackerScreen), findsNothing);

        answer.complete(reply({'message': 'Refused.'}, 400));
        await settle(tester);
        expect(find.text('Refused.'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }, client);
    });

    testWidgets('a refresh that started before a deletion cannot undo it',
        (tester) async {
      await http.runWithClient(() async {
        await open(tester);
        final gate = listGate = Completer<void>();
        final refresh = tester
            .widget<RefreshIndicator>(find.byType(RefreshIndicator))
            .onRefresh();
        await settle(tester);
        listGate = null;

        await tester.tap(find.byIcon(Icons.delete_outline).first);
        await settle(tester);
        await tester.tap(find.text(en('common.delete')));
        await settle(tester);
        server.removeAt(0);
        answer.complete(reply({'success': true}));
        await settle(tester);

        gate.complete(); // the old answer still contains the expense
        await settle(tester);
        await refresh;
        expect(find.text('Second'), findsNothing);
        expect(find.text('First'), findsOneWidget);
        expect(lists, 3, reason: 'the outdated answer is asked again');
      }, client);
    });

    testWidgets('a refused budget goes back; no second save meanwhile',
        (tester) async {
      await http.runWithClient(() async {
        await open(tester);
        await tester.tap(find.byIcon(Icons.savings_outlined));
        await settle(tester);
        await submitForm(tester, en('expense.saveBudget'), amount: '3000');
        expect(find.text(r'$3000.00'), findsOneWidget);
        await tester.tap(find.byIcon(Icons.savings_outlined));
        await settle(tester);
        expect(find.text(en('expense.saveBudget')), findsNothing);

        answer.complete(reply({'success': false}, 500));
        await settle(tester);
        expect(find.text(r'$2400.00'), findsOneWidget);
      }, client);
    });
  });

  // ------------------------------------------------------------------
  // Preferences
  // ------------------------------------------------------------------

  group('preferences', () {
    late List<Map<String, dynamic>> sent;
    late List<Completer<http.Response>> answers;

    http.Client client() => MockClient((request) async {
          if (request.method == 'PATCH') {
            sent.add(jsonDecode(request.body) as Map<String, dynamic>);
            answers.add(Completer<http.Response>());
            return answers.last.future;
          }
          return forward(request);
        });

    setUp(() {
      sent = [];
      answers = [];
    });

    Future<void> open(WidgetTester tester) =>
        pumpScreen(tester, const ProfileScreen(), size: const Size(900, 2600));

    void choose(WidgetTester tester, String current, String next) => tester
        .widgetList<DropdownButton<String>>(find.byType(DropdownButton<String>))
        .firstWhere((d) => d.value == current)
        .onChanged!(next);

    http.Response accepted() => reply({'success': true, 'user': <String, Object>{}});

    testWidgets('quick changes: one request at a time, the last choice wins',
        (tester) async {
      await http.runWithClient(() async {
        await open(tester);
        choose(tester, 'USD', 'EUR');
        await settle(tester);
        expect(AppPreferences.instance.currency, 'EUR');
        choose(tester, 'EUR', 'GBP');
        await settle(tester);
        choose(tester, 'GBP', 'JPY');
        await settle(tester);
        expect(sent, hasLength(1));

        answers[0].complete(accepted());
        await settle(tester);
        expect(sent, hasLength(2));
        expect(sent[1]['preferredCurrency'], 'JPY');
        answers[1].complete(accepted());
        await settle(tester);
        expect(AppPreferences.instance.currency, 'JPY');
        expect(sent, hasLength(2));
      }, client);
    });

    testWidgets('a waiting choice is not sent once the screen is gone',
        (tester) async {
      await http.runWithClient(() async {
        await open(tester);
        choose(tester, 'USD', 'EUR');
        await settle(tester);
        choose(tester, 'EUR', 'GBP');
        await settle(tester);

        // Signed out: whoever signs in next must not receive this choice.
        await tester.pumpWidget(const SizedBox());
        answers[0].complete(accepted());
        await settle(tester);
        expect(sent, hasLength(1));
      }, client);
    });

    testWidgets('a failed save returns to the last saved choice',
        (tester) async {
      await http.runWithClient(() async {
        await open(tester);
        choose(tester, 'USD', 'EUR');
        await settle(tester);
        answers[0].complete(accepted());
        await settle(tester);

        choose(tester, 'EUR', 'GBP');
        await settle(tester);
        answers[1].complete(reply({'message': 'Not saved.'}, 500));
        await settle(tester);
        expect(AppPreferences.instance.currency, 'EUR');
        expect(find.text('Not saved.'), findsOneWidget);
      }, client);
    });
  });
}
