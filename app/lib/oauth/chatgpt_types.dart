/// A client registration is bound to one installation and validated identity.
class ChatGptRegistration {
  const ChatGptRegistration({
    required this.issuer,
    required this.subject,
    required this.clientId,
    required this.hostId,
  });
  final String issuer, subject, clientId, hostId;

  Map<String, String> toJson() => {
    'issuer': issuer,
    'subject': subject,
    'clientId': clientId,
    'hostId': hostId,
  };
  factory ChatGptRegistration.fromJson(Map<String, dynamic> value) =>
      ChatGptRegistration(
        issuer: value['issuer'] as String,
        subject: value['subject'] as String,
        clientId: value['clientId'] as String,
        hostId: value['hostId'] as String,
      );
  @override
  bool operator ==(Object other) =>
      other is ChatGptRegistration &&
      other.issuer == issuer &&
      other.subject == subject &&
      other.clientId == clientId &&
      other.hostId == hostId;
  @override
  int get hashCode => Object.hash(issuer, subject, clientId, hostId);
}

class ChatGptTokens {
  ChatGptTokens({
    required this.registration,
    required this.accessToken,
    required this.refreshToken,
    required this.idToken,
    required this.expiresAt,
    required Set<String> scopes,
  }) : scopes = Set.unmodifiable(scopes);
  final ChatGptRegistration registration;
  final String accessToken, refreshToken, idToken;
  final DateTime expiresAt;
  final Set<String> scopes;
}
