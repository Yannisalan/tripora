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

  const ExpenseTrackerScreen({
    super.key,
    required this.trip,
  });

  @override
  State<ExpenseTrackerScreen> createState() =>
      _ExpenseTrackerScreenState();
}

class _ExpenseTrackerScreenState extends State<ExpenseTrackerScreen> {
  final ExpenseService _expenseService = ExpenseService();
  final TripService _tripService = TripService();

  List<ExpenseModel> _expenses = [];

  double? _budgetAmount;
  String _budgetCurrency = 'USD';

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

  Future<void> _loadExpenses() async {
    if (mounted) {
      setState(() {
        _isLoading = true;
        _error = null;
      });
    }

    try {
      final data = await _expenseService.listExpenses(
        widget.trip.id!,
      );

      if (!mounted) return;

      final rawList = data['expenses'] is List
          ? data['expenses'] as List
          : const <dynamic>[];

      final rawBudget = data['budgetAmount'];

      setState(() {
        _expenses = rawList
            .whereType<Map<String, dynamic>>()
            .map(ExpenseModel.fromJson)
            .toList();

        _budgetAmount = rawBudget is num
            ? _format(rawBudget.toDouble())
            : null;

        _budgetCurrency =
            data['budgetCurrency']?.toString() ?? 'USD';
      });
    } catch (error) {
      appLog('LOAD EXPENSES ERROR: $error');

      if (!mounted) return;

      setState(() {
        _error = _expenseErrorMessage(error);
      });
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  double get _totalSpent {
    return _expenses.fold(
      0.0,
      (sum, expense) => sum + expense.amount,
    );
  }

  String _formatAmount(double amount, [String? from]) {
    return AppPreferences.instance.formatMoney(
      amount,
      from: from ?? _budgetCurrency,
    );
  }

  Map<String, double> _categoryTotals() {
    final totals = <String, double>{};

    for (final expense in _expenses) {
      totals.update(
        expense.category,
        (value) => value + expense.amount,
        ifAbsent: () => expense.amount,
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
        currency: _budgetCurrency,
        availableCurrencies: AppPreferences.validCurrencies,
      ),
    );

    if (saved == null || !mounted) {
      return;
    }

    try {
      if (existing == null) {
        await _expenseService.createExpense(
          tripId: widget.trip.id!,
          expense: saved,
        );
      } else {
        await _expenseService.updateExpense(
          expenseId: existing.id!,
          expense: saved,
        );
      }

      await _loadExpenses();
    } catch (error) {
      appLog('SAVE EXPENSE ERROR: $error');

      if (!mounted) return;

      _showMessage(
        _expenseErrorMessage(error),
        isError: true,
      );
    }
  }

  Future<void> _deleteExpense(ExpenseModel expense) async {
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

    try {
      await _expenseService.deleteExpense(
        expense.id!,
      );

      await _loadExpenses();
    } catch (error) {
      appLog('DELETE EXPENSE ERROR: $error');

      if (!mounted) return;

      _showMessage(
        _expenseErrorMessage(error),
        isError: true,
      );
    }
  }

  Future<void> _editBudget() async {
    final saved = await showModalBottomSheet<double>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _BudgetSheet(
        current: _budgetAmount,
        currency: _budgetCurrency,
      ),
    );

    if (saved == null || !mounted) {
      return;
    }

    try {
      final trip = widget.trip;

      final updated = TripModel(
        id: trip.id,
        destination: trip.destination,
        startDate: trip.startDate,
        endDate: trip.endDate,
        travelers: trip.travelers,
        budget: trip.budget,
        travelStyle: trip.travelStyle,
        interests: trip.interests,
        budgetAmount: saved,
        itinerary: trip.itinerary,
        estimatedCost: trip.estimatedCost,
        createdAt: trip.createdAt,
      );

      await _tripService.updateTrip(
        tripId: trip.id!,
        trip: updated,
      );

      await _loadExpenses();
    } catch (error) {
      appLog('UPDATE BUDGET ERROR: $error');

      if (!mounted) return;

      // updateTrip can rebuild the itinerary with the AI: show only the
      // central localized message, never raw exception text.
      _showMessage(
        context.aiErrorMessage(error),
        isError: true,
      );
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
    return context.aiErrorMessage(error);
  }

  void _showMessage(
    String message, {
    bool isError = false,
  }) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          behavior: SnackBarBehavior.floating,
          backgroundColor: isError
              ? Theme.of(context)
                      .extension<AppStatusColors>()
                      ?.error ??
                  AppColors.error
              : null,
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
            onPressed: _isLoading ? null : _editBudget,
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

    final categories = _categoryTotals().entries.toList()
      ..sort(
        (a, b) => b.value.compareTo(a.value),
      );

    return RefreshIndicator(
      onRefresh: _loadExpenses,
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
          if (categories.isNotEmpty) ...[
            _buildCategoryBreakdown(
              colors,
              categories,
            ),
            const SizedBox(height: 16),
          ],
          _buildExpenseList(colors),
        ],
      );
        },
      ),
    );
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

    final spent = _totalSpent;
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

  Widget _buildExpenseList(
    TriporaColors colors,
  ) {
    if (_expenses.isEmpty) {
      return Container(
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
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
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
            formattedAmount: _formatAmount(
              expense.amount,
              expense.currency,
            ),
            onTap: () => _openExpenseSheet(
              expense,
            ),
            onDelete: () => _deleteExpense(
              expense,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildExpenseTile({
    required ExpenseModel expense,
    required IconData icon,
    required String formattedAmount,
    required VoidCallback onTap,
    required VoidCallback onDelete,
  }) {
    final colors = context.triporaColors;

    return Container(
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
          onTap: onTap,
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
                  onPressed: onDelete,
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
                  items: widget.availableCurrencies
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
  final String currency;

  const _BudgetSheet({
    this.current,
    required this.currency,
  });

  @override
  State<_BudgetSheet> createState() =>
      _BudgetSheetState();
}

class _BudgetSheetState extends State<_BudgetSheet> {
  final _formKey = GlobalKey<FormState>();

  late final TextEditingController _budgetController;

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
      double.parse(
        value.toStringAsFixed(2),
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
                  labelText: context.tr(
                    'expense.budgetCurrency',
                    params: {
                      'currency': widget.currency,
                    },
                  ),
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
            ],
          ),
        ),
        ),
      ),
    );
  }
}