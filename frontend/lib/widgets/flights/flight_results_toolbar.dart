import 'package:flutter/material.dart';

import '../../core/l10n/app_localizations.dart';
import '../../core/theme/app_theme.dart';
import '../../models/flight_offer.dart';

/// Sort (price / departure) and the direct-only filter for flight results.
class FlightResultsToolbar extends StatelessWidget {
  const FlightResultsToolbar({
    super.key,
    required this.sort,
    required this.directOnly,
    required this.onSortChanged,
    required this.onDirectOnlyChanged,
  });

  final FlightSort sort;
  final bool directOnly;
  final ValueChanged<FlightSort> onSortChanged;
  final ValueChanged<bool> onDirectOnlyChanged;

  @override
  Widget build(BuildContext context) {
    final colors = context.triporaColors;
    final scheme = Theme.of(context).colorScheme;

    // Explicit colours: the inherited chip theme left unselected labels
    // nearly invisible on the dark glass background.
    TextStyle labelStyle(bool selected) => TextStyle(
      color: selected ? scheme.onPrimary : colors.textSecondary,
      fontSize: 13,
      fontWeight: FontWeight.w600,
    );
    BorderSide side(bool selected) =>
        BorderSide(color: selected ? scheme.primary : colors.borderStrong);

    Widget sortChip(FlightSort value, String key) {
      final selected = sort == value;
      final label = context.tr(key);
      // Screen readers get a single-choice (radio-style) option: checked
      // state in a mutually exclusive group. The chip's own button/selected
      // semantics are replaced, not added to.
      return Semantics(
        container: true,
        inMutuallyExclusiveGroup: true,
        checked: selected,
        enabled: true,
        label: label,
        onTap: () => onSortChanged(value),
        excludeSemantics: true,
        child: ChoiceChip(
          key: Key('flight-sort-${value.name}'),
          label: Text(label),
          selected: selected,
          onSelected: (_) => onSortChanged(value),
          labelStyle: labelStyle(selected),
          backgroundColor: colors.surface,
          selectedColor: scheme.primary,
          checkmarkColor: scheme.onPrimary,
          side: side(selected),
          materialTapTargetSize: MaterialTapTargetSize.padded,
        ),
      );
    }

    return Wrap(
      spacing: 8,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          context.tr('flights.sortBy'),
          style: TextStyle(
            color: colors.textMuted,
            fontSize: 12,
            fontWeight: FontWeight.w700,
          ),
        ),
        sortChip(FlightSort.price, 'flights.sortPrice'),
        sortChip(FlightSort.departure, 'flights.sortDeparture'),
        // An on/off filter: exposed as checked / not checked on every
        // platform (the chip alone reports "selected" on mobile and
        // "checked" on web).
        Semantics(
          container: true,
          checked: directOnly,
          enabled: true,
          label: context.tr('flights.directOnly'),
          onTap: () => onDirectOnlyChanged(!directOnly),
          excludeSemantics: true,
          child: FilterChip(
            key: const Key('flight-filter-direct'),
            label: Text(context.tr('flights.directOnly')),
            selected: directOnly,
            onSelected: onDirectOnlyChanged,
            labelStyle: labelStyle(directOnly),
            backgroundColor: colors.surface,
            selectedColor: scheme.primary,
            checkmarkColor: scheme.onPrimary,
            side: side(directOnly),
            materialTapTargetSize: MaterialTapTargetSize.padded,
          ),
        ),
      ],
    );
  }
}
