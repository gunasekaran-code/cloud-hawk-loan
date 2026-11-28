import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../l10n/generated/app_localizations.dart';
import '../models/license_status.dart';
import '../models/user_role.dart';
import '../routes/app_routes.dart';
import '../services/session_service.dart';
import '../theme/app_theme.dart';
import '../utils/responsive.dart';

/// Content widths (not screen widths — the web sidebar takes its share) at
/// which the plan cards change layout.
const double _wide = 860;
const double _narrow = 380;

/// Days before the end of a paid plan at which the dashboard starts nudging.
const int _warnWithinDays = 15;

/// Plan hero, current-plan card and status strip for the admin dashboard,
/// driven by license.php. With no [status] yet only the greeting is shown.
class PlanOverview extends StatelessWidget {
  final LicenseStatus? status;
  final String dateLabel;
  final String greeting;

  /// Opens the Subscription screen; null for anyone who can't pay.
  final VoidCallback? onViewPlans;

  const PlanOverview({
    super.key,
    required this.status,
    required this.dateLabel,
    required this.greeting,
    this.onViewPlans,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final look = status == null ? null : _PlanLook.of(status!, l10n);

    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 500),
      curve: Curves.easeOutCubic,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child:
            Transform.translate(offset: Offset(0, (1 - t) * 16), child: child),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _HeroCard(look: look, dateLabel: dateLabel, greeting: greeting),
          if (look != null) ...[
            const SizedBox(height: 16),
            _CurrentPlanCard(look: look, onViewPlans: onViewPlans),
            const SizedBox(height: 16),
            _InfoStrip(look: look, onViewPlans: onViewPlans),
          ],
        ],
      ),
    );
  }
}

/// Shown by the shell in place of any page while the company is locked.
class SubscriptionLockedView extends StatelessWidget {
  final LicenseStatus status;

  const SubscriptionLockedView({super.key, required this.status});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final role = SessionService.instance.currentUser?.role;
    final suspended = status.state == LicenseState.suspended;
    final isAdmin = role == UserRole.admin;
    final hasPlanDashboard = role == UserRole.admin || role == UserRole.owner;
    final message = suspended
        ? l10n.licenseSuspendedBanner
        : isAdmin
            ? l10n.planLockMessageAdmin
            : l10n.planLockMessageStaff;

    return LayoutBuilder(builder: (context, constraints) {
      final mobile = constraints.maxWidth < Breakpoints.tablet;
      return SingleChildScrollView(
        padding: EdgeInsets.all(mobile ? 16 : 32),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: math.max(0, constraints.maxHeight - (mobile ? 32 : 64)),
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: _Panel(
                padding: EdgeInsets.all(mobile ? 24 : 36),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _CrownArt(size: mobile ? 110 : 140, locked: true),
                    const SizedBox(height: 20),
                    Text(
                      suspended
                          ? l10n.planLockSuspendedTitle
                          : l10n.planLockTitle,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: mobile ? 22 : 26,
                        fontWeight: FontWeight.w800,
                        color: AppColors.ink900,
                        letterSpacing: -0.4,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      message,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 15,
                        height: 1.5,
                        color: AppColors.ink600,
                      ),
                    ),
                    const SizedBox(height: 24),
                    if (isAdmin && !suspended)
                      SizedBox(
                        width: double.infinity,
                        child: _PrimaryButton(
                          label: l10n.licenseViewPlansButton,
                          icon: Icons.workspace_premium_outlined,
                          onPressed: () => Navigator.of(context)
                              .pushNamed(AppRoutes.subscription),
                        ),
                      ),
                    if (hasPlanDashboard) ...[
                      const SizedBox(height: 12),
                      SizedBox(
                        width: double.infinity,
                        child: _SoftButton(
                          label: l10n.planLockGoToSubscription,
                          icon: Icons.dashboard_outlined,
                          onPressed: () => Navigator.of(context)
                              .pushNamedAndRemoveUntil(
                                  AppRoutes.subscription, (_) => false),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    });
  }
}

// -----------------------------------------------------------------------------
// STATE → WORDING & COLOURS
// -----------------------------------------------------------------------------

enum _Tone { normal, warning, danger }

class _PlanLook {
  final LicenseStatus s;
  final String chip;
  final String statusWord;
  final String heroMessage;
  final Color statusColor;
  final String planName;
  final String description;
  final String badge;
  final String? dateTitle;
  final String? dateValue;
  final String? daysChip;
  final String info;
  final IconData infoIcon;
  final _Tone tone;
  final String? action;

  const _PlanLook({
    required this.s,
    required this.chip,
    required this.statusWord,
    required this.heroMessage,
    required this.statusColor,
    required this.planName,
    required this.description,
    required this.badge,
    required this.dateTitle,
    required this.dateValue,
    required this.daysChip,
    required this.info,
    required this.infoIcon,
    required this.tone,
    required this.action,
  });

  bool get locked => s.locked;

  factory _PlanLook.of(LicenseStatus s, AppLocalizations l10n) {
    final days = s.daysLeft ?? 0;
    final date = s.expiresAt != null
        ? DateFormat('dd MMM yyyy').format(s.expiresAt!)
        : null;
    final description = s.planDescription ?? l10n.planDefaultDescription;
    final daysChip =
        s.daysLeft != null && !s.locked ? l10n.licenseDaysLeftChip(days) : null;

    switch (s.state) {
      case LicenseState.active:
        final ending = s.daysLeft != null && days <= _warnWithinDays;
        return _PlanLook(
          s: s,
          chip: l10n.planChipYourPlan,
          statusWord: l10n.planWordActive,
          heroMessage: l10n.planHeroActive(l10n.planWordActive),
          statusColor: AppColors.ink900,
          planName: s.planName ?? l10n.planDefaultName,
          description: description,
          badge: l10n.planBadgePremium,
          dateTitle: l10n.planValidUntil,
          dateValue: date ?? l10n.planNoEndDate,
          daysChip: ending ? daysChip : null,
          info: ending
              ? l10n.licensePlanEndingBanner(days, date ?? '')
              : l10n.planInfoActive,
          infoIcon: ending ? Icons.event_busy_rounded : Icons.info_rounded,
          tone: ending ? _Tone.warning : _Tone.normal,
          action: ending ? l10n.planRenewButton : l10n.planUpgradeButton,
        );
      case LicenseState.trial:
        return _PlanLook(
          s: s,
          chip: l10n.planChipYourPlan,
          statusWord: l10n.planWordTrial,
          heroMessage: l10n.planHeroTrial(l10n.planWordTrial),
          statusColor: AppColors.gold700,
          planName: l10n.planTrialName,
          description: description,
          badge: l10n.planBadgeTrial,
          dateTitle: l10n.planTrialEndsOn,
          dateValue: date ?? l10n.planNoEndDate,
          daysChip: daysChip,
          info: l10n.licenseTrialBanner(days, date ?? ''),
          infoIcon: Icons.schedule_rounded,
          tone: days <= 2 ? _Tone.warning : _Tone.normal,
          action: l10n.planChooseButton,
        );
      case LicenseState.expired:
        final trial = s.plan == 'trial';
        return _PlanLook(
          s: s,
          chip: l10n.planChipLocked,
          statusWord: l10n.planWordExpired,
          heroMessage: l10n.planHeroExpired(l10n.planWordExpired),
          statusColor: AppColors.kDanger,
          planName:
              trial ? l10n.planTrialName : (s.planName ?? l10n.planDefaultName),
          description: description,
          badge: l10n.planBadgeExpired,
          dateTitle: date != null ? l10n.planExpiredOn : null,
          dateValue: date,
          daysChip: null,
          info: trial
              ? l10n.licenseTrialExpiredBanner
              : l10n.licensePlanExpiredBanner,
          infoIcon: Icons.lock_clock_rounded,
          tone: _Tone.danger,
          action: trial ? l10n.planChooseButton : l10n.planRenewButton,
        );
      case LicenseState.suspended:
        return _PlanLook(
          s: s,
          chip: l10n.planChipLocked,
          statusWord: l10n.planWordSuspended,
          heroMessage: l10n.planHeroSuspended(l10n.planWordSuspended),
          statusColor: AppColors.kDanger,
          planName: s.planName ?? l10n.planDefaultName,
          description: description,
          badge: l10n.planBadgeLocked,
          dateTitle: null,
          dateValue: null,
          daysChip: null,
          info: l10n.licenseSuspendedBanner,
          infoIcon: Icons.block_rounded,
          tone: _Tone.danger,
          // Only CloudHawk can lift a suspension; paying won't.
          action: null,
        );
    }
  }
}

// -----------------------------------------------------------------------------
// HERO
// -----------------------------------------------------------------------------

class _HeroCard extends StatelessWidget {
  final _PlanLook? look;
  final String dateLabel;
  final String greeting;

  const _HeroCard({
    required this.look,
    required this.dateLabel,
    required this.greeting,
  });

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(28),
      child: Container(
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [AppColors.gold50, AppColors.gold100, AppColors.gold200],
            stops: [0, 0.55, 1],
          ),
          borderRadius: BorderRadius.circular(28),
          border: Border.all(color: AppColors.gold200, width: 1.2),
        ),
        child: Stack(
          children: [
            const Positioned.fill(
              child: CustomPaint(
                painter: _WavePainter(
                  colors: [AppColors.gold200, AppColors.gold300],
                ),
              ),
            ),
            LayoutBuilder(builder: (context, constraints) {
              final w = constraints.maxWidth;
              if (w >= _wide) return _wideLayout();
              if (w >= Breakpoints.tablet) return _tabletLayout();
              return _mobileLayout();
            }),
          ],
        ),
      ),
    );
  }

  Widget _wideLayout() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 24, 28, 24),
      child: Row(
        children: [
          _CrownArt(size: 150, locked: look?.locked ?? false),
          const SizedBox(width: 28),
          Expanded(child: _text(titleSize: 32)),
          if (look?.dateTitle != null) ...[
            const SizedBox(width: 24),
            _ValidityBox(look: look!),
          ],
        ],
      ),
    );
  }

  Widget _tabletLayout() {
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Row(
        children: [
          _CrownArt(size: 116, locked: look?.locked ?? false),
          const SizedBox(width: 20),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _text(titleSize: 26),
                if (look?.dateTitle != null) ...[
                  const SizedBox(height: 16),
                  _ValidityBox(look: look!),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _mobileLayout() {
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: _text(titleSize: 22)),
              const SizedBox(width: 8),
              _CrownArt(size: 88, locked: look?.locked ?? false),
            ],
          ),
          if (look?.dateTitle != null) ...[
            const SizedBox(height: 16),
            _ValidityBox(look: look!, expand: true),
          ],
        ],
      ),
    );
  }

  Widget _text({required double titleSize}) {
    final l = look;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (l != null)
          _Chip(label: l.chip, locked: l.locked)
        else
          Text(
            dateLabel.toUpperCase(),
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.6,
              color: AppColors.gold800,
            ),
          ),
        const SizedBox(height: 12),
        Text.rich(
          TextSpan(children: [
            TextSpan(text: greeting),
            const TextSpan(text: '\u00A0\u00A0👋'),
          ]),
          style: TextStyle(
            fontSize: titleSize,
            height: 1.15,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.6,
            color: AppColors.ink900,
          ),
        ),
        if (l != null) ...[
          const SizedBox(height: 10),
          _statusSentence(l),
        ],
      ],
    );
  }

  /// The hero sentence with the status word in bold, e.g. "is **active**".
  Widget _statusSentence(_PlanLook l) {
    final parts = l.heroMessage.split(l.statusWord);
    const base = TextStyle(fontSize: 15, height: 1.5, color: AppColors.ink700);
    return Text.rich(
      TextSpan(style: base, children: [
        TextSpan(text: parts.first),
        if (parts.length > 1) ...[
          TextSpan(
            text: l.statusWord,
            style: TextStyle(fontWeight: FontWeight.w800, color: l.statusColor),
          ),
          TextSpan(text: parts.sublist(1).join(l.statusWord)),
        ],
      ]),
    );
  }
}

class _Chip extends StatelessWidget {
  final String label;
  final bool locked;

  const _Chip({required this.label, required this.locked});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: AppColors.kSurface.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.gold200),
        boxShadow: [
          BoxShadow(
            color: AppColors.gold400.withValues(alpha: 0.15),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          locked
              ? const Icon(Icons.lock_rounded,
                  size: 16, color: AppColors.kDanger)
              : const _CrownImage(width: 22),
          const SizedBox(width: 8),
          Text(
            label,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: AppColors.ink800,
            ),
          ),
        ],
      ),
    );
  }
}

class _ValidityBox extends StatelessWidget {
  final _PlanLook look;
  final bool expand;

  const _ValidityBox({required this.look, this.expand = false});

  @override
  Widget build(BuildContext context) {
    final danger = look.tone == _Tone.danger;
    return Container(
      width: expand ? double.infinity : null,
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      decoration: BoxDecoration(
        color: AppColors.kSurface.withValues(alpha: 0.75),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.kSurface),
        boxShadow: [
          BoxShadow(
            color: AppColors.gold500.withValues(alpha: 0.14),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            danger ? Icons.event_busy_rounded : Icons.calendar_month_rounded,
            size: 30,
            color: danger ? AppColors.kDanger : AppColors.gold600,
          ),
          const SizedBox(width: 14),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  look.dateTitle!,
                  style:
                      const TextStyle(fontSize: 12.5, color: AppColors.ink500),
                ),
                const SizedBox(height: 2),
                Text(
                  look.dateValue!,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: danger ? AppColors.kDanger : AppColors.ink900,
                  ),
                ),
                if (look.daysChip != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    look.daysChip!,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: look.tone == _Tone.warning
                          ? AppColors.kWarning
                          : AppColors.gold700,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// CURRENT PLAN
// -----------------------------------------------------------------------------

class _CurrentPlanCard extends StatelessWidget {
  final _PlanLook look;
  final VoidCallback? onViewPlans;

  const _CurrentPlanCard({required this.look, required this.onViewPlans});

  @override
  Widget build(BuildContext context) {
    return _Panel(
      waves: true,
      child: LayoutBuilder(builder: (context, constraints) {
        final w = constraints.maxWidth;
        final mobile = w < Breakpoints.tablet;
        if (w >= _wide) {
          // No IntrinsicHeight here: the feature grid sizes itself with a
          // LayoutBuilder, which can't report intrinsic dimensions.
          return Row(
            children: [
              Expanded(flex: 5, child: _summary(context, 30)),
              Container(
                width: 1,
                height: 140,
                margin: const EdgeInsets.symmetric(horizontal: 20),
                color: AppColors.gold200,
              ),
              Expanded(flex: 6, child: _features(4, 64)),
              const SizedBox(width: 16),
              _SealBadge(label: look.badge, locked: look.locked, size: 140),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(child: _summary(context, mobile ? 24 : 28)),
                const SizedBox(width: 12),
                _SealBadge(
                  label: look.badge,
                  locked: look.locked,
                  size: mobile ? 92 : 120,
                ),
              ],
            ),
            const Divider(height: 36, color: AppColors.gold200),
            _features(w < _narrow ? 2 : 4, mobile ? 54 : 64),
          ],
        );
      }),
    );
  }

  Widget _summary(BuildContext context, double nameSize) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          AppLocalizations.of(context).planCurrentPlan,
          style: const TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w700,
            color: AppColors.ink900,
          ),
        ),
        const SizedBox(height: 4),
        ShaderMask(
          shaderCallback: (r) => LinearGradient(
            colors: look.locked
                ? const [AppColors.ink500, AppColors.ink700]
                : const [AppColors.gold500, AppColors.gold700],
          ).createShader(r),
          child: Text(
            look.planName,
            style: TextStyle(
              fontSize: nameSize,
              height: 1.2,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.5,
              color: Colors.white,
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          look.description,
          style: const TextStyle(
              fontSize: 14, height: 1.4, color: AppColors.ink600),
        ),
        if (onViewPlans != null) ...[
          const SizedBox(height: 16),
          _SoftButton(
            label: AppLocalizations.of(context).planViewDetails,
            trailing: Icons.chevron_right_rounded,
            onPressed: onViewPlans!,
          ),
        ],
      ],
    );
  }

  Widget _features(int columns, double circle) {
    return Builder(builder: (context) {
      final l10n = AppLocalizations.of(context);
      final items = [
        (Icons.people_alt_outlined, l10n.planFeatureCustomers),
        (Icons.payments_outlined, l10n.planFeatureCollections),
        (Icons.insert_chart_outlined_rounded, l10n.planFeatureReports),
        (Icons.groups_2_outlined, l10n.planFeatureChits),
      ];
      return LayoutBuilder(builder: (context, c) {
        const gap = 12.0;
        final itemWidth = (c.maxWidth - gap * (columns - 1)) / columns;
        return Center(
          child: Wrap(
            spacing: gap,
            runSpacing: 18,
            children: [
              for (final (icon, label) in items)
                SizedBox(
                  width: itemWidth,
                  child: _Feature(
                    icon: icon,
                    label: label,
                    circle: circle,
                    locked: look.locked,
                  ),
                ),
            ],
          ),
        );
      });
    });
  }
}

class _Feature extends StatelessWidget {
  final IconData icon;
  final String label;
  final double circle;
  final bool locked;

  const _Feature({
    required this.icon,
    required this.label,
    required this.circle,
    required this.locked,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Stack(
          clipBehavior: Clip.none,
          children: [
            Container(
              width: circle,
              height: circle,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: const LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [AppColors.gold50, AppColors.gold100],
                ),
                border: Border.all(color: AppColors.gold200),
                boxShadow: [
                  BoxShadow(
                    color: AppColors.gold300.withValues(alpha: 0.25),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Icon(
                icon,
                size: circle * 0.45,
                color: locked ? AppColors.ink400 : AppColors.ink800,
              ),
            ),
            if (locked)
              Positioned(
                right: -2,
                bottom: -2,
                child: Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: AppColors.ink700,
                    shape: BoxShape.circle,
                    border: Border.all(color: AppColors.kSurface, width: 2),
                  ),
                  child: const Icon(Icons.lock_rounded,
                      size: 11, color: Colors.white),
                ),
              ),
          ],
        ),
        const SizedBox(height: 10),
        Text(
          label,
          textAlign: TextAlign.center,
          maxLines: 2,
          style: TextStyle(
            fontSize: 13,
            height: 1.3,
            fontWeight: FontWeight.w600,
            color: locked ? AppColors.ink400 : AppColors.ink800,
          ),
        ),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// STATUS STRIP
// -----------------------------------------------------------------------------

class _InfoStrip extends StatelessWidget {
  final _PlanLook look;
  final VoidCallback? onViewPlans;

  const _InfoStrip({required this.look, required this.onViewPlans});

  @override
  Widget build(BuildContext context) {
    final accent = switch (look.tone) {
      _Tone.normal => AppColors.gold500,
      _Tone.warning => AppColors.kWarning,
      _Tone.danger => AppColors.kDanger,
    };
    final normal = look.tone == _Tone.normal;
    final action = look.action != null && onViewPlans != null
        ? (look.locked
            ? _PrimaryButton(
                label: look.action!,
                icon: Icons.workspace_premium_outlined,
                onPressed: onViewPlans!,
              )
            : _SoftButton(
                label: look.action!,
                icon: Icons.trending_up_rounded,
                onPressed: onViewPlans!,
              ))
        : null;

    final icon = Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: normal
              ? const [AppColors.gold400, AppColors.gold600]
              : [accent.withValues(alpha: 0.75), accent],
        ),
        boxShadow: [
          BoxShadow(
            color: accent.withValues(alpha: 0.3),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Icon(look.infoIcon, color: Colors.white, size: 22),
    );
    final text = Text(
      look.info,
      style: TextStyle(
        fontSize: 14.5,
        height: 1.45,
        fontWeight: FontWeight.w500,
        color: look.tone == _Tone.danger ? AppColors.kDanger : AppColors.ink800,
      ),
    );

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: normal
              ? const [AppColors.gold50, AppColors.gold100]
              : [
                  accent.withValues(alpha: 0.07),
                  accent.withValues(alpha: 0.03)
                ],
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: normal ? AppColors.gold200 : accent.withValues(alpha: 0.3),
        ),
      ),
      child: LayoutBuilder(builder: (context, constraints) {
        if (constraints.maxWidth < Breakpoints.tablet) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: [
                icon,
                const SizedBox(width: 14),
                Expanded(child: text)
              ]),
              if (action != null) ...[const SizedBox(height: 14), action],
            ],
          );
        }
        return Row(
          children: [
            icon,
            const SizedBox(width: 16),
            Expanded(child: text),
            if (action != null) ...[const SizedBox(width: 16), action],
          ],
        );
      }),
    );
  }
}

// -----------------------------------------------------------------------------
// SHARED PIECES
// -----------------------------------------------------------------------------

/// White card with the soft gold waves on its right edge.
class _Panel extends StatelessWidget {
  final Widget child;
  final bool waves;
  final EdgeInsetsGeometry? padding;

  const _Panel({required this.child, this.waves = true, this.padding});

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.kSurface.withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: AppColors.gold100, width: 1.2),
        boxShadow: [
          BoxShadow(
            color: AppColors.ink900.withValues(alpha: 0.06),
            blurRadius: 24,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(24),
        child: Stack(
          children: [
            if (waves)
              const Positioned.fill(
                child: CustomPaint(
                  painter: _WavePainter(
                    colors: [AppColors.gold50, AppColors.gold100],
                  ),
                ),
              ),
            Padding(
              padding: padding ?? EdgeInsets.all(context.isMobile ? 18 : 28),
              child: child,
            ),
          ],
        ),
      ),
    );
  }
}

class _SoftButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final IconData? trailing;
  final VoidCallback onPressed;

  const _SoftButton({
    required this.label,
    required this.onPressed,
    this.icon,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    return OutlinedButton(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        backgroundColor: AppColors.gold100,
        foregroundColor: AppColors.ink900,
        side: const BorderSide(color: AppColors.gold300, width: 1.2),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 20, color: AppColors.ink800),
            const SizedBox(width: 8),
          ],
          Flexible(
            child: Text(
              label,
              style:
                  const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: 6),
            Icon(trailing, size: 20, color: AppColors.ink800),
          ],
        ],
      ),
    );
  }
}

class _PrimaryButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final VoidCallback onPressed;

  const _PrimaryButton({
    required this.label,
    required this.icon,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return ElevatedButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: 20),
      label: Text(
        label,
        style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
      ),
    );
  }
}

/// Crown on a pedestal with a shield — check mark while usable, lock when not.
class _CrownArt extends StatelessWidget {
  final double size;
  final bool locked;

  const _CrownArt({required this.size, required this.locked});

  @override
  Widget build(BuildContext context) {
    final shield = size * 0.42;
    return SizedBox(
      width: size,
      height: size * 0.85,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          // Pedestal
          Positioned(
            left: size * 0.08,
            right: size * 0.12,
            bottom: 0,
            height: size * 0.16,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [AppColors.gold300, AppColors.gold600],
                ),
                borderRadius:
                    BorderRadius.all(Radius.elliptical(size * 0.5, size * 0.1)),
                boxShadow: [
                  BoxShadow(
                    color: AppColors.gold600.withValues(alpha: 0.35),
                    blurRadius: size * 0.1,
                    offset: Offset(0, size * 0.04),
                  ),
                ],
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: size * 0.1,
            top: size * 0.24,
            child: _CrownImage(width: size * 0.9),
          ),
          if (size >= 90) ...[
            Positioned(
              left: 0,
              top: size * 0.32,
              child: Icon(Icons.auto_awesome,
                  size: size * 0.12, color: AppColors.gold400),
            ),
            Positioned(
              right: size * 0.18,
              top: 0,
              child: Icon(Icons.auto_awesome,
                  size: size * 0.09, color: AppColors.gold300),
            ),
          ],
          // Shield
          Positioned(
            right: 0,
            bottom: size * 0.04,
            width: shield,
            height: shield,
            child: Stack(
              alignment: Alignment.center,
              children: [
                ShaderMask(
                  shaderCallback: (r) => LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: locked
                        ? const [Color(0xFFF87171), AppColors.kDanger]
                        : const [AppColors.gold200, AppColors.gold600],
                  ).createShader(r),
                  child: Icon(Icons.shield_rounded,
                      size: shield, color: Colors.white),
                ),
                Padding(
                  padding: EdgeInsets.only(bottom: shield * 0.06),
                  child: Icon(
                    locked ? Icons.lock_rounded : Icons.check_rounded,
                    size: shield * 0.45,
                    color: locked ? Colors.white : AppColors.gold800,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The gold crown artwork (assets/images/crown.png, transparent background).
class _CrownImage extends StatelessWidget {
  final double width;

  const _CrownImage({required this.width});

  @override
  Widget build(BuildContext context) {
    return Image.asset(
      'assets/images/crown.png',
      width: width,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.medium,
      // A missing asset must not break the dashboard.
      errorBuilder: (_, __, ___) => Icon(Icons.workspace_premium_rounded,
          size: width * 0.6, color: AppColors.gold500),
    );
  }
}

/// Rosette seal with ribbon tails, like a printed certificate badge.
class _SealBadge extends StatelessWidget {
  final String label;
  final bool locked;
  final double size;

  const _SealBadge({
    required this.label,
    required this.locked,
    required this.size,
  });

  @override
  Widget build(BuildContext context) {
    final ring = locked ? AppColors.ink200 : AppColors.gold200;
    return SizedBox(
      width: size,
      height: size * 1.08,
      child: Stack(
        alignment: Alignment.topCenter,
        children: [
          Positioned.fill(
            child: CustomPaint(painter: _SealPainter(locked: locked)),
          ),
          SizedBox(
            width: size,
            height: size,
            child: Padding(
              padding: EdgeInsets.all(size * 0.22),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (locked)
                    Icon(Icons.lock_rounded, size: size * 0.13, color: ring)
                  else
                    _CrownImage(width: size * 0.24),
                  SizedBox(height: size * 0.03),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      label,
                      style: TextStyle(
                        fontSize: size * 0.13,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 0.8,
                        color: Colors.white,
                        shadows: [
                          Shadow(
                            color: Colors.black.withValues(alpha: 0.25),
                            blurRadius: 3,
                            offset: const Offset(0, 1),
                          ),
                        ],
                      ),
                    ),
                  ),
                  SizedBox(height: size * 0.02),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: List.generate(
                      3,
                      (_) => Icon(Icons.star_rounded,
                          size: size * 0.07, color: ring),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SealPainter extends CustomPainter {
  final bool locked;

  const _SealPainter({required this.locked});

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    final c = Offset(s / 2, s / 2);
    final outer = s * 0.46;
    final light = locked ? AppColors.ink300 : AppColors.gold300;
    final mid = locked ? AppColors.ink500 : AppColors.gold500;
    final dark = locked ? AppColors.ink700 : AppColors.gold700;
    final deep = locked ? AppColors.ink800 : AppColors.gold800;

    // Ribbon tails, drawn first so the seal sits on top of them.
    final tail = Paint()..color = dark;
    for (final dir in [-1.0, 1.0]) {
      final x = c.dx + dir * s * 0.16;
      final path = Path()
        ..moveTo(x - s * 0.1, c.dy + s * 0.2)
        ..lineTo(x + s * 0.1, c.dy + s * 0.2)
        ..lineTo(x + s * 0.1 + dir * s * 0.04, size.height)
        ..lineTo(x + dir * s * 0.02, size.height - s * 0.07)
        ..lineTo(x - s * 0.1 + dir * s * 0.04, size.height)
        ..close();
      canvas.drawPath(path, tail);
    }

    // Scalloped rosette.
    const points = 28;
    final rosette = Path();
    for (var i = 0; i <= points * 2; i++) {
      final a = math.pi * i / points - math.pi / 2;
      final r = i.isEven ? outer : outer * 0.88;
      final p = Offset(c.dx + r * math.cos(a), c.dy + r * math.sin(a));
      i == 0 ? rosette.moveTo(p.dx, p.dy) : rosette.lineTo(p.dx, p.dy);
    }
    rosette.close();
    // A blurred copy rather than canvas.drawShadow, whose tessellation of
    // this many-pointed concave path can stall the raster thread.
    canvas.drawPath(
      rosette.shift(Offset(0, s * 0.025)),
      Paint()
        ..color = deep.withValues(alpha: 0.35)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, s * 0.03),
    );
    canvas.drawPath(
      rosette,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [light, mid, dark],
        ).createShader(Rect.fromCircle(center: c, radius: outer)),
    );

    final inner = outer * 0.74;
    canvas.drawCircle(
      c,
      inner,
      Paint()
        ..shader = RadialGradient(
          colors: [mid, deep],
        ).createShader(Rect.fromCircle(center: c, radius: inner)),
    );
    canvas.drawCircle(
      c,
      inner,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = s * 0.015
        ..color = light,
    );
    canvas.drawCircle(
      c,
      inner * 0.9,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = s * 0.006
        ..color = light.withValues(alpha: 0.6),
    );
  }

  @override
  bool shouldRepaint(covariant _SealPainter old) => old.locked != locked;
}

/// Two soft overlapping waves sweeping up the right-hand side.
class _WavePainter extends CustomPainter {
  final List<Color> colors;

  const _WavePainter({required this.colors});

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final startX = w * (w > _wide ? 0.55 : 0.4);

    final back = Path()
      ..moveTo(startX, h)
      ..cubicTo(w * 0.72, h * 0.75, w * 0.78, h * 0.15, w, h * 0.05)
      ..lineTo(w, h)
      ..close();
    canvas.drawPath(back, Paint()..color = colors[0].withValues(alpha: 0.45));

    final front = Path()
      ..moveTo(startX + w * 0.12, h)
      ..cubicTo(w * 0.8, h * 0.85, w * 0.86, h * 0.4, w, h * 0.35)
      ..lineTo(w, h)
      ..close();
    canvas.drawPath(front, Paint()..color = colors[1].withValues(alpha: 0.35));
  }

  @override
  bool shouldRepaint(covariant _WavePainter old) => old.colors != colors;
}
