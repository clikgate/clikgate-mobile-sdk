import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/carousel/carousel.dart';
import 'package:clikgate_engage/src/runtime/extensions.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import '../kit.dart';

RenderRequest carousel(String id, int slides, {Map<String, Object?>? settings, bool rtl = false}) => requestOf(id,
    format: 'inline_carousel',
    layout: carouselLayout(slides, carousel: settings),
    texts: carouselTexts(slides),
    rtl: rtl);

int front(WidgetTester tester) => tester.state<CarouselState>(find.byType(MessageCarousel)).front;

Future<void> frames(WidgetTester tester, [int count = 30]) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

/// The carousel's own node, by its name.
SemanticsData node(WidgetTester tester, [String label = 'Carousel']) =>
    find.semantics.byLabel(label).evaluate().single.getSemanticsData();

/// The values the dots say (nodes with a value and no name).
List<String> dots(WidgetTester tester) => [
      for (final node in tester.semantics.simulatedAccessibilityTraversal())
        if (node.label.isEmpty && node.value.isNotEmpty) node.value,
    ];

/// A screen reader is on (the carousel then never moves by itself).
void screenReaderOn(WidgetTester tester) {
  tester.platformDispatcher.accessibilityFeaturesTestValue =
      const FakeAccessibilityFeatures(accessibleNavigation: true);
  addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
}

List<String> heard(WidgetTester tester) => [for (final said in tester.takeAnnouncements()) said.message];

void main() {
  messageTest('the carousel is named and says the slide in front; next and previous say where they lead',
      (tester, kit) async {
    screenReaderOn(tester);
    kit.source.places['home_top'] = one(carousel('iam_car', 3, settings: {'movement': 'swipe'}));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    await kit.settle();
    var data = node(tester);
    expect(data.value, 'Slide 1 of 3');
    expect(data.increasedValue, 'Slide 2 of 3');
    expect(data.decreasedValue, isEmpty, reason: 'without loop there is nothing before the first slide');
    expect(data.hasAction(SemanticsAction.increase), isTrue);
    expect(data.hasAction(SemanticsAction.decrease), isFalse);
    expect(dots(tester), ['Slide 1 of 3']);
    // The slide's own words follow the carousel's name
    expect(spoken(tester), containsAllInOrder(<String>['Carousel', 'Slide 0']));

    // Next, as a screen reader asks for it: the reader reads the new value itself, so nothing is announced
    tester.semantics.increase(find.semantics.byLabel('Carousel'));
    await frames(tester);
    expect(front(tester), 1);
    data = node(tester);
    expect(data.value, 'Slide 2 of 3');
    expect(data.increasedValue, 'Slide 3 of 3');
    expect(data.decreasedValue, 'Slide 1 of 3');
    expect(dots(tester), ['Slide 2 of 3']);
    expect(heard(tester), isEmpty);

    // A swipe: the new slide is announced
    await tester.drag(find.byType(MessageCarousel), const Offset(-500, 0), warnIfMissed: false);
    await frames(tester);
    expect(front(tester), 2);
    expect(heard(tester), ['Slide 3 of 3']);
    data = node(tester);
    expect(data.value, 'Slide 3 of 3');
    expect(data.hasAction(SemanticsAction.increase), isFalse, reason: 'the last slide, without loop');
    tester.semantics.decrease(find.semantics.byLabel('Carousel'));
    await frames(tester);
    expect(front(tester), 1);
    expect(heard(tester), isEmpty);
    await kit.settle();
    expectNothingEscaped(tester);
  });

  messageTest('with no indicator: the same name, value, next and previous and announcement, and no dots',
      (tester, kit) async {
    screenReaderOn(tester);
    kit.source.places['home_top'] =
        one(carousel('iam_car', 3, settings: {'movement': 'swipe', 'loop': true, 'indicator': 'none'}));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    await kit.settle();
    final data = node(tester);
    expect(data.value, 'Slide 1 of 3');
    expect(data.decreasedValue, 'Slide 3 of 3', reason: 'with loop the slide before the first is the last');
    expect(data.hasAction(SemanticsAction.decrease), isTrue);
    expect(dots(tester), isEmpty);
    await tester.drag(find.byType(MessageCarousel), const Offset(-500, 0), warnIfMissed: false);
    await frames(tester);
    expect(heard(tester), ['Slide 2 of 3']);
    tester.semantics.decrease(find.semantics.byLabel('Carousel'));
    await frames(tester);
    expect(front(tester), 0);
    expect(node(tester).value, 'Slide 1 of 3');
    await kit.settle();
  });

  for (final indicator in ['dots', 'counter']) {
    messageTest('the $indicator say the slide in front too', (tester, kit) async {
      kit.source.places['home_top'] =
          one(carousel('iam_car', 4, settings: {'movement': 'swipe', 'indicator': indicator}));
      await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
      await kit.settle();
      expect(dots(tester), ['Slide 1 of 4']);
    });
  }

  messageTest('the words are the app\'s when it gave the add-on its own', (tester, kit) async {
    kit.runtime.words
      ..['carousel'] = 'Àwòrán'
      ..['slide_of'] = '{n} nínú {m}';
    kit.source.places['home_top'] = one(carousel('iam_car', 2, settings: {'movement': 'swipe'}));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    await kit.settle();
    final data = node(tester, 'Àwòrán');
    expect(data.value, '1 nínú 2');
    expect(data.increasedValue, '2 nínú 2');
    expect(dots(tester), ['1 nínú 2']);
  });

  messageTest('nothing is announced while no screen reader is on, as the slides move by themselves',
      (tester, kit) async {
    kit.source.places['home_top'] = one(carousel('iam_car', 3));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    await kit.settle();
    await tester.pump(const Duration(seconds: 6));
    await frames(tester);
    expect(front(tester), 1);
    expect(node(tester).value, 'Slide 2 of 3');
    expect(heard(tester), isEmpty);
    await kit.settle(const Duration(seconds: 6));
  });
}
