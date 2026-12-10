import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api_client.dart';
import '../../core/api_exception.dart';
import '../../core/models/user.dart';
import '../session/session_controller.dart';

class ContactsState {
  const ContactsState({
    this.users = const <User>[],
    this.loading = false,
    this.error,
    this.loaded = false,
  });

  final List<User> users;
  final bool loading;
  final String? error;
  final bool loaded;

  ContactsState copyWith({
    List<User>? users,
    bool? loading,
    String? error,
    bool clearError = false,
    bool? loaded,
  }) {
    return ContactsState(
      users: users ?? this.users,
      loading: loading ?? this.loading,
      error: clearError ? null : (error ?? this.error),
      loaded: loaded ?? this.loaded,
    );
  }
}

final contactsProvider =
    StateNotifierProvider<ContactsController, ContactsState>((ref) {
  final token = ref.watch(sessionProvider.select((state) => state.token));
  final controller = ContactsController(ref);
  if (token != null && token.isNotEmpty) {
    controller.load();
  }
  return controller;
});

class ContactsController extends StateNotifier<ContactsState> {
  ContactsController(this._ref) : super(const ContactsState());

  final Ref _ref;
  bool _fetching = false;

  ApiClient get _api => _ref.read(apiClientProvider);

  Future<void> load() => _refresh(initial: true);

  Future<void> refresh() => _refresh(initial: false);

  Future<void> _refresh({required bool initial}) async {
    if (_fetching) return;
    _fetching = true;
    if (initial && state.users.isEmpty) {
      state = state.copyWith(loading: true, clearError: true);
    }
    try {
      final users = await _api.users();
      if (!mounted) return;
      state = ContactsState(users: users, loading: false, loaded: true);
    } on ApiException catch (error) {
      if (!mounted) return;
      state = state.copyWith(loading: false, error: error.displayMessage);
    } catch (_) {
      if (!mounted) return;
      state = state.copyWith(loading: false, error: '无法加载联系人列表');
    } finally {
      _fetching = false;
    }
  }
}
