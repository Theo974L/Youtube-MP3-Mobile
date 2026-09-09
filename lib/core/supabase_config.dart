/// Configuration Supabase pour les Rooms (écoute synchronisée).
///
/// COMMENT REMPLIR CE FICHIER :
///
/// 1. Crée un compte sur https://supabase.com (gratuit, sans carte bancaire).
/// 2. « New project » → choisis la région **Europe (eu-central-1 Frankfurt)**
///    ou **eu-west** : c'est le meilleur compromis pour un usage France/Italie
///    (30 à 50 ms aller-retour, imperceptible pour de la musique synchronisée).
/// 3. Une fois le projet créé : Settings → API.
/// 4. Copie « Project URL » dans [supabaseUrl] et la clé « anon public »
///    dans [supabaseAnonKey].
///
/// La clé « anon » est prévue pour être publique côté application : elle ne
/// donne aucun accès privilégié. Garde en revanche la clé « service_role »
/// strictement secrète, elle ne doit JAMAIS apparaître ici.
///
/// Tant que ces deux champs sont vides, l'application fonctionne normalement
/// mais l'onglet Rooms affiche un message d'explication au lieu de planter.
///
/// À savoir sur le palier gratuit : le projet est mis en pause après environ
/// une semaine sans aucune activité (il suffit de le relancer depuis le
/// tableau de bord), et le nombre de connexions temps réel simultanées est
/// plafonné. Largement suffisant pour écouter à quelques-uns.
library;

/// Racine du projet : PAS l'adresse « /rest/v1/ » affichée dans la doc API,
/// mais bien le domaine seul.
const String supabaseUrl = 'https://ivqaoiiuneenccnfpxby.supabase.co';

/// Clé publique du projet (Settings → API). Conçue pour être embarquée dans
/// l'application : elle n'ouvre aucun accès privilégié. Ne jamais mettre ici
/// la clé secrète (`sb_secret_…` / `service_role`).
const String supabasePublishableKey =
    'sb_publishable_M1C2AcgFpeO6akhiGicf0g_2CINb4mp';

/// Vrai si les identifiants ci-dessus ont été renseignés.
bool get isSupabaseConfigured =>
    supabaseUrl.isNotEmpty && supabasePublishableKey.isNotEmpty;
