import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/preferences/app_preferences.dart';
import '../../core/design/glass/glass_background.dart';
import '../../core/design/glass/glass_tokens.dart';
import '../../core/theme/app_theme.dart';
import '../../core/l10n/app_localizations.dart';
import '../../core/network/ai_error.dart';
import '../../core/utils/logger.dart';
import '../../models/expense_model.dart';
import '../../models/trip_model.dart';
import '../../services/expense_service.dart';
import '../../services/trip_service.dart';
import '../../widgets/gradient_button.dart';

const _categories = {
  'transport': 'transport',
  'accommodation': 'accommodation',
  'food': 'food',
  'activities': 'activities',
  'shopping': 'shopping',
  'health': 'health',
};

const _paymentMethods = {
  'cash': 'cash',
  'card': 'card',
  'mobile': 'mobile',
};

/// Full expense tracker for a single trip.
/// Brand gradient behind the budget summary with an 18% black scrim
/// composited into each stop: same hues, and white text (secondary at 90%)
/// reaches WCAG AA 4.5:1 even on the light #3B82F6 end, where plain white
/// is only 3.7:1.
final LinearGradient _summaryGradient = LinearGradient(
  begin: AppColors.brandGradient.begin,
  end: AppColors.brandGradient.end,
  stops: AppColors.brandGradient.stops,
  colors: [
    for (final c in AppColors.brandGradient.colors)
      Color.alphaBlend(const Color(0x2E000000), c),
  ],
);

const Color _summarySecondaryText = Color(0xE6FFFFFF);

class ExpenseTrackerScreen extends StatefulWidget {
  final TripModel trip;

  /// Called when a new budget starts saving, with a future that completes
  /// with the saved change, or null if saving failed. It never throws, and
  /// can complete after this screen is gone.
  final void Function(Future<BudgetChange?> save)? onBudgetSave;

  const ExpenseTrackerScreen({
    super.key,
    required this.trip,
    this.onBudgetSave,
  });

  @override
  State<ExpenseTrackerScreen> createState() =>
      _ExpenseTrackerScreenState();
}

class _ExpenseTrackerScreenState extends State<ExpenseTrackerScreen> {
  final ExpenseService _expenseService = ExpenseService();
  final TripService _tripService = TripService();

  List<ExpenseModel> _expenses = [];

  /// Always set together. An amount without a currency is a budget whose
  /// currency nobody knows; it is shown without one, and without totals.
  double? _budgetAmount;
  String? _budgetCurrency;

  bool _isLoading = true;
  String? _error;

  double _format(double value) {
    return double.parse(value.toStringAsFixed(2));
  }

  @override
  void initState() {
    super.initState();
    _loadExpenses();
  }

  /// Expenses whose change the backend has not confirmed yet, by id. New
  /// ones have a temporary negative id. They cannot be changed again until
  /// it answers.
  final Set<int> _pendingIds = {};
  int _nextTemporaryId = -1;
  bool _savingBudget = false;

  /// Counts local changes, so a list requested before one is not shown
  /// after it.
  int _changeSeq = 0;

  /// Loads the list. A [quiet] load keeps the current one on screen, also
  /// when it fails.
  Future<void> _loadExpenses({bool quiet = false}) async {
    if (!mounted) return;

    // Totals need the exchange rates, and the load at app start may have
    // failed. Never throws; the screen rebuilds when new rates arrive.
    unawaited(AppPreferences.instance.ensureRates());

    if (!quiet) {
      setState(() {
        _isLoading = true;
        _error = null;
      });
    }

    final changeSeq = _changeSeq;

    try {
      final data = await _expenseService.listExpenses(
        widget.trip.id!,
      );

      if (!mounted) return;

      // Changed while loading: this answer may miss the change, so ask
      // again, once every change still being saved has finished.
      if (quiet && _pendingIds.isNotEmpty) {
        _reloadWhenSettled = true;
        return;
      }
      if (quiet && changeSeq != _changeSeq) {
        return _loadExpenses(quiet: true);
      }

      final rawList = data['expenses'] is List
          ? data['expenses'] as List
          : const <dynamic>[];

      // Only a currency the backend marks as the budget's own is used. It
      // reports an amount in an unknown currency separately.
      final known = data['budgetCurrencyKnown'] == true;
      final rawBudget =
          data['budgetAmount'] ?? data['unconfirmedBudgetAmount'];

      setState(() {
        _expenses = rawList
            .whereType<Map<String, dynamic>>()
            .map(ExpenseModel.fromJson)
            .toList();

        _budgetAmount = rawBudget is num
            ? _format(rawBudget.toDouble())
            : null;

        _budgetCurrency =
            known && rawBudget is num ? data['budgetCurrency']?.toString() : null;
      });
    } catch (error) {
      appLog('LOAD EXPENSES ERROR: $error');

      if (!mounted) return;

      if (quiet) {
        _showMessage(_expenseErrorMessage(error), isError: true);
        return;
      }

      setState(() {
        _error = _expenseErrorMessage(error);
      });
    } finally {
      if (mounted && !quiet) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  bool _reloadWhenSettled = false;

  /// Shows a change at once, saves it with [save], then keeps the backend's
  /// version or, if it fails, undoes the change and shows why.
  ///
  /// [before] is the expense as it was (null when adding), [after] as it
  /// will be (null when deleting).
  Future<void> _applyChange({
    required ExpenseModel? before,
    required ExpenseModel? after,
    required Future<ExpenseModel?> Function() save,
  }) async {
    final id = (before ?? after)!.id!;
    if (!_pendingIds.add(id)) return;

    _changeSeq++;
    setState(() => _replaceExpense(id, after));

    ExpenseModel? result;
    Object? failure;
    try {
      result = await save();
    } catch (error) {
      appLog('CHANGE EXPENSE ERROR: $error');
      failure = error;
      result = before;
    }

    if (failure != null) {
      _showMessage(_expenseErrorMessage(failure), isError: true);
    }

    if (!mounted) return;

    _changeSeq++;
    _pendingIds.remove(id);
    setState(() => _replaceExpense(id, result));

    if (failure != null) {
      // The change may have been saved although its answer was lost, or the
      // expense may be gone: show what the backend has.
      _reloadWhenSettled = true;
    }

    if (_reloadWhenSettled && _pendingIds.isEmpty) {
      _reloadWhenSettled = false;
      await _loadExpenses(quiet: true);
    }
  }

  /// Puts [expense] in place of the one with [id] (null removes it), in the
  /// backend's order: newest date first, then newest entry.
  void _replaceExpense(int id, ExpenseModel? expense) {
    _expenses = [
      for (final item in _expenses)
        if (item.id != id && item.id != expense?.id) item,
      ?expense,
    ];
    if (expense == null) return;

    DateTime day(ExpenseModel e) =>
        DateTime(e.date.year, e.date.month, e.date.day);
    // An expense still being added has no creation time: it is the newest.
    final unsaved = DateTime(9999);
    _expenses.sort((a, b) {
      final byDate = day(b).compareTo(day(a));
      return byDate != 0
          ? byDate
          : (b.createdAt ?? unsaved).compareTo(a.createdAt ?? unsaved);
    });
  }

  /// The currency of everything on this screen: the budget's own, whatever
  /// the preferred currency is. Without a budget it is the preferred one;
  /// null when the budget's currency is unknown.
  String? get _totalsCurrency => _budgetAmount == null
      ? AppPreferences.instance.currency
      : _budgetCurrency;

  /// Whether [expense] can never be converted: new expenses cannot have its
  /// currency any more, and there is no exchange rate for it. It is left out
  /// of the totals, and the screen says so.
  bool _isUnsupported(ExpenseModel expense) =>
      expense.currency != _totalsCurrency &&
      !AppPreferences.validCurrencies.contains(expense.currency);

  Iterable<ExpenseModel> get _countedExpenses =>
      _expenses.where((expense) => !_isUnsupported(expense));

  /// Whether every counted expense can be converted into [_totalsCurrency]
  /// with the rates loaded now. When not, no total may be shown: [AppPreferences.convert] returns the amount
  /// unchanged without a rate, so a sum would mix currencies.
  bool get _canTotal {
    final currency = _totalsCurrency;
    return currency != null &&
        _countedExpenses.every(
          (expense) => AppPreferences.instance.canConvert(
            expense.currency,
            to: currency,
          ),
        );
  }

  /// [expense]'s amount in [_totalsCurrency]. Only meaningful when
  /// [_canTotal].
  double _inBudgetCurrency(ExpenseModel expense) {
    return AppPreferences.instance.convert(
      expense.amount,
      from: expense.currency,
      to: _totalsCurrency,
    );
  }

  /// In [_totalsCurrency]. Only meaningful when [_canTotal].
  ///
  /// Rounded to cents: conversion can leave a tiny excess, which would count
  /// as over budget when exactly the budget is spent.
  double get _totalSpent {
    return _format(
      _countedExpenses.fold(
        0.0,
        (sum, expense) => sum + _inBudgetCurrency(expense),
      ),
    );
  }

  /// [amount], which is in [_totalsCurrency]. No symbol if that is unknown.
  String _formatAmount(double amount) {
    final currency = _totalsCurrency;
    if (currency == null) return amount.toStringAsFixed(2);
    return AppPreferences.instance
        .formatMoney(amount, from: currency, to: currency);
  }

  /// [expense]'s amount in [_totalsCurrency], or in its own currency when it
  /// cannot be converted.
  String _formatExpense(ExpenseModel expense) {
    final prefs = AppPreferences.instance;
    final currency = _totalsCurrency;
    return prefs.formatMoney(
      expense.amount,
      from: expense.currency,
      to: currency != null && prefs.canConvert(expense.currency, to: currency)
          ? currency
          : expense.currency,
    );
  }

  /// In [_totalsCurrency]. Only meaningful when [_canTotal].
  Map<String, double> _categoryTotals() {
    final totals = <String, double>{};

    for (final expense in _countedExpenses) {
      final amount = _inBudgetCurrency(expense);
      totals.update(
        expense.category,
        (value) => value + amount,
        ifAbsent: () => amount,
      );
    }

    return totals;
  }

  IconData _categoryIcon(String category) {
    switch (category.toLowerCase()) {
      case 'transport':
        return Icons.directions_car_outlined;
      case 'accommodation':
        return Icons.hotel_outlined;
      case 'food':
        return Icons.restaurant_outlined;
      case 'activities':
        return Icons.attractions_outlined;
      case 'shopping':
        return Icons.shopping_bag_outlined;
      case 'health':
        return Icons.favorite_outline;
      default:
        return Icons.receipt_long_outlined;
    }
  }

  Future<void> _openExpenseSheet([
    ExpenseModel? existing,
  ]) async {
    if (_pendingIds.contains(existing?.id)) return;

    if (_budgetAmount == null) {
      await _editBudget();

      if (!mounted || _budgetAmount == null) {
        return;
      }
    }

    final saved = await showModalBottomSheet<ExpenseModel>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _ExpenseFormSheet(
        existing: existing,
        currency: _budgetCurrency ?? AppPreferences.instance.currency,
        availableCurrencies: AppPreferences.validCurrencies,
      ),
    );

    if (saved == null || !mounted) {
      return;
    }

    final tripId = widget.trip.id!;

    if (existing == null) {
      await _applyChange(
        before: null,
        after: ExpenseModel(
          id: _nextTemporaryId--,
          tripId: tripId,
          amount: saved.amount,
          currency: saved.currency,
          category: saved.category,
          description: saved.description,
          date: saved.date,
          paymentMethod: saved.paymentMethod,
        ),
        save: () => _expenseService.createExpense(
          tripId: tripId,
          expense: saved,
        ),
      );
    } else {
      await _applyChange(
        before: existing,
        after: existing.copyWith(
          amount: saved.amount,
          currency: saved.currency,
          category: saved.category,
          description: saved.description,
          date: saved.date,
          paymentMethod: saved.paymentMethod,
        ),
        save: () => _expenseService.updateExpense(
          expenseId: existing.id!,
          expense: saved,
        ),
      );
    }
  }

  Future<void> _deleteExpense(ExpenseModel expense) async {
    if (_pendingIds.contains(expense.id)) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        title: Text(
          dialogContext.tr('expense.deleteTitle'),
        ),
        content: Text(
          dialogContext.tr('expense.deleteMessage'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(
              dialogContext,
              false,
            ),
            child: Text(
              dialogContext.tr('common.cancel'),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(
              dialogContext,
              true,
            ),
            style: TextButton.styleFrom(
              foregroundColor:
                  Theme.of(dialogContext)
                          .extension<AppStatusColors>()
                          ?.error ??
                      AppColors.error,
            ),
            child: Text(
              dialogContext.tr('common.delete'),
            ),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) {
      return;
    }

    await _applyChange(
      before: expense,
      after: null,
      save: () async {
        await _expenseService.deleteExpense(expense.id!);
        return null;
      },
    );
  }

  Future<void> _editBudget() async {
    if (_savingBudget) return;

    final change = await showModalBottomSheet<BudgetChange>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _BudgetSheet(
        current: _budgetAmount,
        // A new budget starts in the preferred currency. An unknown currency
        // is left empty: only the user can tell which one it is.
        currency: _totalsCurrency,
      ),
    );

    if (change == null || !mounted) {
      return;
    }

    final previous = (amount: _budgetAmount, currency: _budgetCurrency);
    final budget = change.budget;
    if (budget?.amount == previous.amount &&
        budget?.currency == previous.currency) {
      return; // Saved without changing anything.
    }

    // Shown and usable at once; saved in the background.
    setState(() {
      _budgetAmount = budget?.amount;
      _budgetCurrency = budget?.currency;
      _savingBudget = true;
    });
    final save = _saveBudget(change, previous);
    widget.onBudgetSave?.call(save);
  }

  Future<BudgetChange?> _saveBudget(
    BudgetChange change,
    ({double? amount, String? currency}) previous,
  ) async {
    try {
      final trip = widget.trip;

      final stored = await _tripService.updateTrip(
        tripId: trip.id!,
        trip: trip.withBudget(change.budget),
        budgetChanged: true,
      );
      if (stored.budgetCurrency != change.budget?.currency) {
        // A backend that does not know the field: nothing was confirmed.
        throw StateError('Budget currency was not saved.');
      }

      if (mounted) setState(() => _savingBudget = false);
      return change;
    } catch (error) {
      appLog('UPDATE BUDGET ERROR: $error');

      // updateTrip can rebuild the itinerary with the AI: show only the
      // central localized message, never raw exception text.
      _showMessage(aiErrorMessage(error), isError: true);

      if (mounted) {
        setState(() {
          _budgetAmount = previous.amount;
          _budgetCurrency = previous.currency;
          _savingBudget = false;
        });
        // The budget may have been saved although its answer was lost.
        unawaited(_loadExpenses(quiet: true));
      }
      return null;
    }
  }

  /// Text for a failed expense load, save or delete. ExpenseService's own
  /// messages (`Exception: <text>`) are kept, as on Trip Details. A network
  /// failure (http's ClientException carries the API URL) or any other
  /// error gets the central localized message, never raw exception text.
  String _expenseErrorMessage(Object error) {
    if (!isNetworkFailure(error)) {
      final message = error.toString();
      if (message.startsWith('Exception: ')) {
        return message.substring('Exception: '.length);
      }
    }
    return aiErrorMessage(error);
  }

  /// Kept because a change can fail after the user left this screen, and
  /// they saw it succeed: the message must still appear.
  late ScaffoldMessengerState _messenger;
  late Color _errorColor;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _messenger = ScaffoldMessenger.of(context);
    _errorColor =
        Theme.of(context).extension<AppStatusColors>()?.error ??
            AppColors.error;
  }

  void _showMessage(
    String message, {
    bool isError = false,
  }) {
    if (!_messenger.mounted) return;

    _messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          behavior: SnackBarBehavior.floating,
          backgroundColor: isError ? _errorColor : null,
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: AppPreferences.instance,
      builder: (context, _) => _buildScaffold(context),
    );
  }

  Widget _buildScaffold(BuildContext context) {
    final colors = context.triporaColors;

    return GlassBackground(
      child: Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        title: Text(
          context.tr('expense.tracker'),
        ),
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        actions: [
          IconButton(
            tooltip: context.tr('expense.setTripBudget'),
            onPressed: _isLoading || _savingBudget ? null : _editBudget,
            icon: const Icon(
              Icons.savings_outlined,
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _isLoading
            ? null
            : () => _openExpenseSheet(),
        icon: const Icon(Icons.add),
        label: Text(
          context.tr('expense.add'),
        ),
      ),
      body: _buildBody(colors),
      ),
    );
  }

  Widget _buildBody(TriporaColors colors) {
    if (_isLoading) {
      return const Center(
        child: CircularProgressIndicator(),
      );
    }

    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.error_outline,
                size: 48,
                color: colors.appStatus.error,
              ),
              const SizedBox(height: 12),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: colors.textSecondary,
                ),
              ),
              const SizedBox(height: 16),
              GradientButton(
                onPressed: _loadExpenses,
                height: 44,
                child: Text(
                  context.tr('common.retry'),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final categories = [
      if (_canTotal) ..._categoryTotals().entries,
    ]..sort(
        (a, b) => b.value.compareTo(a.value),
      );

    return RefreshIndicator(
      onRefresh: () => _loadExpenses(quiet: true),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final gutter = TriporaBreakpoints.gutterFor(
            constraints.maxWidth,
            maxContentWidth: 920,
          );
          return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        // Bottom: room for the floating "Add" button plus the device inset.
        padding: EdgeInsets.fromLTRB(
          gutter,
          16,
          gutter,
          96 + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          _buildSummaryCard(colors),
          const SizedBox(height: 16),
          ..._buildUnsupportedNote(colors),
          if (categories.isNotEmpty) ...[
            _buildCategoryBreakdown(
              colors,
              categories,
            ),
            const SizedBox(height: 16),
          ],
          ..._buildExpenseList(colors),
        ],
      );
        },
      ),
    );
  }

  /// Says which expenses the totals leave out, and why.
  List<Widget> _buildUnsupportedNote(TriporaColors colors) {
    // Without a known currency there are no totals to leave them out of.
    if (_totalsCurrency == null) return const [];
    final currencies = {
      for (final expense in _expenses)
        if (_isUnsupported(expense)) expense.currency,
    };
    if (currencies.isEmpty) return const [];

    return [
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline, size: 18, color: colors.textSecondary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              context.tr(
                'expense.notInTotals',
                params: {'currencies': currencies.join(', ')},
              ),
              style: TextStyle(
                fontSize: 13,
                height: 1.4,
                color: colors.textSecondary,
              ),
            ),
          ),
        ],
      ),
      const SizedBox(height: 16),
    ];
  }

  Widget _buildSummaryCard(
    TriporaColors colors,
  ) {
    final budget = _budgetAmount;

    if (budget == null) {
      return Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          gradient: _summaryGradient,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(
              Icons.savings_outlined,
              color: Colors.white,
              size: 32,
            ),
            const SizedBox(height: 12),
            Text(
              context.tr('expense.setBudgetTitle'),
              style: const TextStyle(
                fontSize: 21,
                fontWeight: FontWeight.w800,
                color: Colors.white,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              context.tr('expense.setBudgetDescription'),
              style: const TextStyle(
                fontSize: 13,
                color: _summarySecondaryText,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 16),
            SizedBox(
              height: 44,
              child: ElevatedButton.icon(
                onPressed: _editBudget,
                icon: const Icon(Icons.add),
                label: Text(
                  context.tr('expense.setBudget'),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: const Color(0xFF0B1220),
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    final canTotal = _canTotal;
    final spent = canTotal ? _totalSpent : 0.0;
    final ratio = budget > 0 ? spent / budget : 0.0;
    final overBudget = ratio > 1.0;

    final progressColor = overBudget
        ? colors.appStatus.error
        : ratio >= 0.90
            ? colors.appStatus.warning
            : colors.appStatus.success;

    return TweenAnimationBuilder<double>(
      tween: Tween<double>(
        begin: 0,
        end: spent,
      ),
      // Collapses to zero when the OS asks for reduced motion.
      duration: GlassMotion.resolve(
        context,
        const Duration(milliseconds: 700),
      ),
      curve: Curves.easeOutCubic,
      builder: (
        context,
        animatedSpent,
        child,
      ) {
        final animatedRatio =
            budget > 0 ? animatedSpent / budget : 0.0;

        final animatedProgress =
            animatedRatio.clamp(0.0, 1.0);

        final animatedRemaining =
            budget - animatedSpent;

        return Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            gradient: _summaryGradient,
            borderRadius: BorderRadius.circular(20),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment:
                    MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      context.tr('expense.tripBudget'),
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: _summarySecondaryText,
                      ),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: _editBudget,
                    style: TextButton.styleFrom(
                      foregroundColor: Colors.white,
                      padding: EdgeInsets.zero,
                      minimumSize: const Size(0, 32),
                    ),
                    icon: const Icon(
                      Icons.edit_outlined,
                      size: 16,
                    ),
                    label: Text(
                      context.tr('common.edit'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                _formatAmount(budget),
                style: const TextStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.w800,
                  color: Colors.white,
                ),
              ),
              if (!canTotal) ...[
                const SizedBox(height: 12),
                Text(
                  context.tr(
                    _budgetCurrency == null
                        ? 'expense.budgetCurrencyUnknown'
                        : 'expense.ratesUnavailable',
                  ),
                  style: const TextStyle(
                    fontSize: 13,
                    color: _summarySecondaryText,
                    height: 1.4,
                  ),
                ),
                if (_budgetCurrency == null) ...[
                  const SizedBox(height: 16),
                  ElevatedButton(
                    onPressed: _editBudget,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.white,
                      foregroundColor: const Color(0xFF0B1220),
                      minimumSize: const Size(0, 44),
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: Text(context.tr('expense.chooseCurrency')),
                  ),
                ],
              ] else ...[
              const SizedBox(height: 18),
              Row(
                mainAxisAlignment:
                    MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      context.tr('expense.spent'),
                      style: const TextStyle(
                        fontSize: 13,
                        color: _summarySecondaryText,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  // The amount is never truncated: it scales down if a
                  // narrow phone cannot fit it next to the label.
                  Flexible(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerRight,
                      child: Text(
                        _formatAmount(animatedSpent),
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: TweenAnimationBuilder<double>(
                  tween: Tween<double>(
                    begin: 0,
                    end: animatedProgress,
                  ),
                  duration: GlassMotion.resolve(
                    context,
                    const Duration(milliseconds: 700),
                  ),
                  curve: Curves.easeOutCubic,
                  builder: (
                    context,
                    progressValue,
                    _,
                  ) {
                    return LinearProgressIndicator(
                      value: progressValue,
                      minHeight: 9,
                      backgroundColor: Colors.white24,
                      valueColor:
                          AlwaysStoppedAnimation<Color>(
                        progressColor,
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment:
                    CrossAxisAlignment.start,
                children: [
                  Flexible(
                    child: Text(
                      context.tr(
                        'expense.percentUsed',
                        params: {
                          'n': (animatedRatio * 100)
                              .toStringAsFixed(0),
                        },
                      ),
                      style: const TextStyle(
                        fontSize: 12,
                        color: _summarySecondaryText,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      animatedRatio > 1
                          ? context.tr(
                              'expense.overBudgetBy',
                              params: {
                                'amount': _formatAmount(
                                  -animatedRemaining,
                                ),
                              },
                            )
                          : context.tr(
                              'expense.remaining',
                              params: {
                                'amount': _formatAmount(
                                  animatedRemaining,
                                ),
                              },
                            ),
                      textAlign: TextAlign.end,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ],
              ),
              if (overBudget) ...[
                const SizedBox(height: 14),
                TweenAnimationBuilder<double>(
                  tween: Tween<double>(
                    begin: 0.0,
                    end: 1.0,
                  ),
                  duration: GlassMotion.resolve(
                    context,
                    const Duration(milliseconds: 500),
                  ),
                  curve: Curves.easeOutBack,
                  builder: (
                    context,
                    value,
                    child,
                  ) {
                    return Opacity(
                      opacity: value.clamp(0.0, 1.0),
                      child: Transform.scale(
                        scale: 0.96 + (0.04 * value),
                        child: child,
                      ),
                    );
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(
                        alpha: 0.12,
                      ),
                      borderRadius:
                          BorderRadius.circular(12),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.warning_amber_rounded,
                          color: Colors.white,
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            context.tr(
                              'expense.overBudgetWarning',
                            ),
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _buildCategoryBreakdown(
    TriporaColors colors,
    List<MapEntry<String, double>> categories,
  ) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: colors.border,
        ),
      ),
      child: Column(
        crossAxisAlignment:
            CrossAxisAlignment.start,
        children: [
          Text(
            context.tr('expense.byCategory'),
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: colors.textPrimary,
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: categories
                .map(
                  (entry) => Chip(
                    avatar: Icon(
                      _categoryIcon(entry.key),
                      size: 16,
                      color: colors.textSecondary,
                    ),
                    label: Text(
                      '${_categoryLabel(entry.key)}  '
                      '${_formatAmount(entry.value)}',
                    ),
                    side: BorderSide(
                      color: colors.border,
                    ),
                    backgroundColor:
                        colors.surfaceSecondary,
                    labelStyle: TextStyle(
                      color: colors.textSecondary,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                    visualDensity:
                        VisualDensity.compact,
                  ),
                )
                .toList(),
          ),
        ],
      ),
    );
  }

  /// One entry per list item, so the page only builds the visible ones.
  List<Widget> _buildExpenseList(
    TriporaColors colors,
  ) {
    if (_expenses.isEmpty) {
      return [
        Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: colors.border,
          ),
        ),
        child: Column(
          children: [
            Icon(
              Icons.receipt_long_outlined,
              size: 40,
              color: colors.textMuted,
            ),
            const SizedBox(height: 10),
            Text(
              context.tr('expense.noExpenses'),
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: colors.textPrimary,
              ),
            ),
            const SizedBox(height: 5),
            Text(
              context.tr('expense.noExpensesDescription'),
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                color: colors.textMuted,
              ),
            ),
            const SizedBox(height: 14),
            GradientButton(
              onPressed: () => _openExpenseSheet(),
              height: 44,
              child: Text(
                context.tr('expense.add'),
              ),
            ),
          ],
        ),
      ),
      ];
    }

    return [
        Text(
          context.tr('expense.allExpenses'),
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            color: colors.textPrimary,
          ),
        ),
        const SizedBox(height: 12),
        ..._expenses.map(
          (expense) => _buildExpenseTile(
            expense: expense,
            icon: _categoryIcon(
              expense.category,
            ),
            formattedAmount: _formatExpense(expense),
            onTap: () => _openExpenseSheet(
              expense,
            ),
            onDelete: () => _deleteExpense(
              expense,
            ),
          ),
        ),
    ];
  }

  Widget _buildExpenseTile({
    required ExpenseModel expense,
    required IconData icon,
    required String formattedAmount,
    required VoidCallback onTap,
    required VoidCallback onDelete,
  }) {
    final colors = context.triporaColors;
    // Dimmed and locked until the backend confirms the change.
    final pending = _pendingIds.contains(expense.id);

    return AnimatedOpacity(
      key: ValueKey(expense.id),
      opacity: pending ? 0.6 : 1,
      duration: GlassMotion.resolve(
        context,
        const Duration(milliseconds: 150),
      ),
      child: Container(
      margin: const EdgeInsets.only(
        bottom: 10,
      ),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: colors.border,
        ),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: pending ? null : onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 12,
            ),
            // On narrow phones the amount moves under the description
            // instead of squeezing it; nothing is dropped.
            child: LayoutBuilder(
              builder: (context, rowConstraints) {
              final stacked = rowConstraints.maxWidth < 340;
              return Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: colors.surfaceSecondary,
                    borderRadius:
                        BorderRadius.circular(12),
                  ),
                  child: Icon(
                    icon,
                    size: 20,
                    color: colors.textSecondary,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment:
                        CrossAxisAlignment.start,
                    children: [
                      Text(
                        expense.description.isNotEmpty
                            ? expense.description
                            : _categoryLabel(
                                expense.category,
                              ),
                        maxLines: 1,
                        overflow:
                            TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: colors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${_categoryLabel(expense.category)} · '
                        '${_formatDate(expense.date)}',
                        style: TextStyle(
                          fontSize: 12,
                          color: colors.textMuted,
                        ),
                      ),
                      if (stacked) ...[
                        const SizedBox(height: 4),
                        Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(
                                text: formattedAmount,
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700,
                                  color: colors.textPrimary,
                                ),
                              ),
                              TextSpan(
                                text: ' · ${_paymentMethodLabel(
                                  expense.paymentMethod,
                                )}',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: colors.textMuted,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (!stacked) ...[
                const SizedBox(width: 8),
                Column(
                  crossAxisAlignment:
                      CrossAxisAlignment.end,
                  children: [
                    Text(
                      formattedAmount,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: colors.textPrimary,
                      ),
                    ),
                    Text(
                      _paymentMethodLabel(
                        expense.paymentMethod,
                      ),
                      style: TextStyle(
                        fontSize: 11,
                        color: colors.textMuted,
                      ),
                    ),
                  ],
                ),
                ],
                IconButton(
                  tooltip: context.tr(
                    'common.delete',
                  ),
                  onPressed: pending ? null : onDelete,
                  iconSize: 18,
                  color: colors.textMuted,
                  icon: const Icon(
                    Icons.delete_outline,
                  ),
                ),
              ],
            );
              },
            ),
          ),
        ),
      ),
      ),
    );
  }

  String _formatDate(DateTime date) {
    const months = [
      'jan',
      'feb',
      'mar',
      'apr',
      'may',
      'jun',
      'jul',
      'aug',
      'sep',
      'oct',
      'nov',
      'dec',
    ];

    final month = context.tr(
      'date.monthShort.${months[date.month - 1]}',
    );

    return '${date.day} '
        '$month '
        '${date.year}';
  }

  String _categoryLabel(String category) {
    final slug = _categories[category.toLowerCase()] ?? 'other';
    return context.tr('expense.category.$slug');
  }

  String _paymentMethodLabel(String method) {
    final slug = _paymentMethods[method.toLowerCase()] ?? 'other';
    return context.tr('expense.paymentMethod.$slug');
  }
}

// ============================================================
// ADD / EDIT EXPENSE SHEET
// ============================================================

class _ExpenseFormSheet extends StatefulWidget {
  final ExpenseModel? existing;
  final String currency;
  final List<String> availableCurrencies;

  const _ExpenseFormSheet({
    this.existing,
    required this.currency,
    required this.availableCurrencies,
  });

  @override
  State<_ExpenseFormSheet> createState() =>
      _ExpenseFormSheetState();
}

class _ExpenseFormSheetState
    extends State<_ExpenseFormSheet> {
  final _formKey = GlobalKey<FormState>();

  late final TextEditingController _amountController;
  late final TextEditingController _descriptionController;

  late String _currency;
  late String _category;
  late DateTime _date;
  late String _paymentMethod;

  @override
  void initState() {
    super.initState();

    final existing = widget.existing;

    _amountController = TextEditingController(
      text: existing != null
          ? existing.amount.toStringAsFixed(2)
          : '',
    );

    _descriptionController = TextEditingController(
      text: existing?.description ?? '',
    );

    _currency = existing?.currency ?? widget.currency;
    _category = existing?.category ?? 'other';
    _date = existing?.date ?? DateTime.now();
    _paymentMethod =
        existing?.paymentMethod ?? 'other';
  }

  @override
  void dispose() {
    _amountController.dispose();
    _descriptionController.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date.isAfter(DateTime.now())
          ? DateTime.now()
          : _date,
      firstDate: DateTime(2000),
      lastDate: DateTime.now(),
    );

    if (picked != null) {
      setState(() {
        _date = picked;
      });
    }
  }

  void _save() {
    if (!_formKey.currentState!.validate()) {
      return;
    }

    final amount = double.tryParse(
      _amountController.text.trim(),
    );

    if (amount == null || amount <= 0) {
      _showError(
        context.tr('expense.invalidAmount'),
      );
      return;
    }

    Navigator.pop(
      context,
      ExpenseModel(
        id: widget.existing?.id,
        tripId: widget.existing?.tripId,
        amount: amount,
        currency: _currency,
        category: _category,
        description:
            _descriptionController.text.trim(),
        date: _date,
        paymentMethod: _paymentMethod,
      ),
    );
  }

  void _showError(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.triporaColors;
    final existing = widget.existing;

    return Padding(
      padding: EdgeInsets.only(
        left: 16,
        right: 16,
        top: 16,
        bottom:
            MediaQuery.of(context).viewInsets.bottom +
                16,
      ),
      child: Container(
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(20),
        ),
        padding: const EdgeInsets.all(20),
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment:
                  CrossAxisAlignment.stretch,
              children: [
                Text(
                  existing == null
                      ? context.tr('expense.add')
                      : context.tr('expense.edit'),
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: colors.textPrimary,
                  ),
                ),
                const SizedBox(height: 16),

                TextFormField(
                  controller: _amountController,
                  keyboardType:
                      const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: InputDecoration(
                    labelText:
                        context.tr('expense.amount'),
                    hintText: '0.00',
                  ),
                  validator: (value) {
                    final parsed = double.tryParse(
                      value?.trim() ?? '',
                    );

                    if (parsed == null || parsed <= 0) {
                      return context.tr(
                        'expense.positiveAmount',
                      );
                    }

                    return null;
                  },
                ),

                const SizedBox(height: 16),

                DropdownButtonFormField<String>(
                  isExpanded: true,
                  initialValue: _currency,
                  decoration: InputDecoration(
                    labelText:
                        context.tr('expense.currency'),
                  ),
                  items: {
                    // An older expense keeps a currency that new ones
                    // cannot have any more.
                    if (widget.existing != null) widget.existing!.currency,
                    ...widget.availableCurrencies,
                  }
                      .map(
                        (currency) =>
                            DropdownMenuItem<String>(
                          value: currency,
                          child: Text(currency),
                        ),
                      )
                      .toList(),
                  onChanged: (value) {
                    if (value != null) {
                      setState(() {
                        _currency = value;
                      });
                    }
                  },
                ),

                const SizedBox(height: 16),

                DropdownButtonFormField<String>(
                  isExpanded: true,
                  initialValue: _category,
                  decoration: InputDecoration(
                    labelText:
                        context.tr('expense.category'),
                  ),
                  items: expenseCategories
                      .map(
                        (category) =>
                            DropdownMenuItem<String>(
                          value: category,
                          child: Text(
                            _categoryLabel(
                              category,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: (value) {
                    if (value != null) {
                      setState(() {
                        _category = value;
                      });
                    }
                  },
                ),

                const SizedBox(height: 16),

                TextFormField(
                  controller: _descriptionController,
                  maxLength: 255,
                  decoration: InputDecoration(
                    labelText:
                        context.tr('expense.description'),
                    hintText: context.tr(
                      'expense.descriptionHint',
                    ),
                  ),
                ),

                const SizedBox(height: 8),

                InkWell(
                  onTap: _pickDate,
                  borderRadius:
                      BorderRadius.circular(12),
                  child: InputDecorator(
                    decoration: InputDecoration(
                      labelText:
                          context.tr('expense.date'),
                      border: OutlineInputBorder(
                        borderRadius:
                            BorderRadius.circular(12),
                      ),
                      suffixIcon: const Icon(
                        Icons.calendar_today_outlined,
                      ),
                    ),
                    child: Text(
                      '${_date.year}-'
                      '${_date.month.toString().padLeft(2, '0')}-'
                      '${_date.day.toString().padLeft(2, '0')}',
                    ),
                  ),
                ),

                const SizedBox(height: 16),

                DropdownButtonFormField<String>(
                  isExpanded: true,
                  initialValue: _paymentMethod,
                  decoration: InputDecoration(
                    labelText: context.tr(
                      'expense.paymentMethod',
                    ),
                  ),
                  items: paymentMethods
                      .map(
                        (method) =>
                            DropdownMenuItem<String>(
                          value: method,
                          child: Text(
                            _paymentMethodLabel(method),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: (value) {
                    if (value != null) {
                      setState(() {
                        _paymentMethod = value;
                      });
                    }
                  },
                ),

                const SizedBox(height: 20),

                SizedBox(
                  height: 52,
                  child: GradientButton(
                    onPressed: _save,
                    height: 52,
                    child: Text(
                      existing == null
                          ? context.tr('expense.add')
                          : context.tr('common.save'),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _categoryLabel(String category) {
    final slug = _categories[category.toLowerCase()] ?? 'other';
    return context.tr('expense.category.$slug');
  }

  String _paymentMethodLabel(String method) {
    final slug = _paymentMethods[method.toLowerCase()] ?? 'other';
    return context.tr('expense.paymentMethod.$slug');
  }
}

// ============================================================
// BUDGET EDITOR SHEET
// ============================================================

class _BudgetSheet extends StatefulWidget {
  final double? current;

  /// Null when unknown: the user then has to choose one.
  final String? currency;

  const _BudgetSheet({
    this.current,
    this.currency,
  });

  @override
  State<_BudgetSheet> createState() =>
      _BudgetSheetState();
}

class _BudgetSheetState extends State<_BudgetSheet> {
  final _formKey = GlobalKey<FormState>();

  late final TextEditingController _budgetController;
  late String? _currency =
      AppPreferences.validCurrencies.contains(widget.currency)
          ? widget.currency
          : null;

  @override
  void initState() {
    super.initState();

    _budgetController = TextEditingController(
      text: widget.current?.toStringAsFixed(2) ?? '',
    );
  }

  @override
  void dispose() {
    _budgetController.dispose();
    super.dispose();
  }

  void _save() {
    if (!_formKey.currentState!.validate()) {
      return;
    }

    final value = double.parse(
      _budgetController.text.trim(),
    );

    Navigator.pop(
      context,
      (
        budget: (
          amount: double.parse(
            value.toStringAsFixed(2),
          ),
          currency: _currency!,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.triporaColors;

    return Padding(
      padding: EdgeInsets.only(
        left: 16,
        right: 16,
        top: 16,
        bottom:
            MediaQuery.of(context).viewInsets.bottom +
                16,
      ),
      child: Container(
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(20),
        ),
        padding: const EdgeInsets.all(20),
        child: SingleChildScrollView(
          child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment:
                CrossAxisAlignment.stretch,
            children: [
              Text(
                context.tr('expense.setTripBudget'),
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  color: colors.textPrimary,
                ),
              ),

              const SizedBox(height: 16),

              TextFormField(
                controller: _budgetController,
                autofocus: true,
                keyboardType:
                    const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: InputDecoration(
                  labelText: context.tr('expense.tripBudget'),
                  hintText: '0.00',
                ),
                validator: (value) {
                  final parsed = double.tryParse(
                    value?.trim() ?? '',
                  );

                  if (parsed == null || parsed <= 0) {
                    return context.tr(
                      'expense.positiveBudget',
                    );
                  }

                  return null;
                },
              ),

              const SizedBox(height: 16),

              DropdownButtonFormField<String>(
                key: const Key('budget-currency'),
                isExpanded: true,
                initialValue: _currency,
                decoration: InputDecoration(
                  labelText: context.tr('expense.currency'),
                  // The number stays as typed; say so when that matters.
                  helperText: widget.current != null &&
                          widget.currency != null &&
                          _currency != widget.currency
                      ? context.tr('expense.budgetNotConverted')
                      : null,
                  helperMaxLines: 3,
                ),
                items: [
                  for (final currency in AppPreferences.validCurrencies)
                    DropdownMenuItem<String>(
                      value: currency,
                      child: Text(currency),
                    ),
                ],
                validator: (value) => value == null
                    ? context.tr('expense.chooseCurrency')
                    : null,
                onChanged: (value) => setState(() => _currency = value),
              ),

              const SizedBox(height: 20),

              SizedBox(
                height: 52,
                child: GradientButton(
                  onPressed: _save,
                  height: 52,
                  child: Text(
                    context.tr('expense.saveBudget'),
                  ),
                ),
              ),

              if (widget.current != null) ...[
                const SizedBox(height: 8),
                TextButton(
                  onPressed: () => Navigator.pop<BudgetChange>(
                    context,
                    (budget: null),
                  ),
                  style: TextButton.styleFrom(
                    foregroundColor: colors.appStatus.error,
                    minimumSize: const Size(0, 44),
                  ),
                  child: Text(context.tr('expense.removeBudget')),
                ),
              ],
            ],
          ),
        ),
        ),
      ),
    );
  }
}