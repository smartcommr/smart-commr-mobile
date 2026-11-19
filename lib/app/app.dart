import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:go_router/go_router.dart';

import '../core/l10n/hausa_fallback_delegates.dart';
import '../core/security/app_lock_cubit.dart';
import '../core/sync/sync_cubit.dart';
import '../core/sync/sync_engine.dart';
import '../core/theme/app_theme.dart';
import '../features/auth/presentation/session_cubit.dart';
import '../l10n/gen/app_localizations.dart';
import 'app_lock_gate.dart';
import 'di.dart';
import 'locale_cubit.dart';
import 'opt_in_tools_cubit.dart';
import 'project_context_cubit.dart';

class SmartCommrApp extends StatelessWidget {
  const SmartCommrApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MultiBlocProvider(
      providers: [
        BlocProvider(create: (_) => LocaleCubit(getIt())),
        BlocProvider(create: (_) => OptInToolsCubit(getIt())),
        BlocProvider(
            create: (_) =>
                ProjectContextCubit(getIt(), getIt<SyncEngine>())..load()),
        BlocProvider.value(value: getIt<AppLockCubit>()..init()),
        BlocProvider.value(value: getIt<SessionCubit>()..recompute()),
        // App-wide: the banner lives on the grid but the counts it shows are
        // changed by capture, by My Work and by the engine itself.
        BlocProvider.value(value: getIt<SyncCubit>()..refresh()),
      ],
      child: BlocBuilder<LocaleCubit, Locale?>(
        builder: (context, locale) {
          return MaterialApp.router(
            title: 'SMART CoMM-R',
            debugShowCheckedModeBanner: false,
            theme: AppTheme.light(),
            locale: locale,
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
              // Framework chrome has no `ha` translations upstream —
              // these prevent a hard crash in Hausa (see delegate docs).
              HausaMaterialLocalizationsDelegate(),
              HausaCupertinoLocalizationsDelegate(),
            ],
            routerConfig: getIt<GoRouter>(),
            builder: (context, child) => AppLockGate(child: child!),
          );
        },
      ),
    );
  }
}
