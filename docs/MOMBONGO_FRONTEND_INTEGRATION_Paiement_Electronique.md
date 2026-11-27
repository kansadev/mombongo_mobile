# Intégrer le paiement électronique Moko Afrika dans Flutter et Vue.js

Ce guide décrit le contrat actuel de MombongoAPI pour une vente Mobile Money ou Carte Bancaire. Flutter et Vue.js utilisent les mêmes routes et envoient un JWT Mombongo dans l’en-tête `Authorization: Bearer <jwt>`. Configurer l’URL de l’API par environnement. Les identifiants Moko et les clés de signature restent côté serveur.

## Parcours de caisse

1. Afficher le total de la vente et choisir le montant net payé. Pour un paiement intégral, ce montant correspond au total. Pour un acompte, il doit être strictement supérieur à zéro et inférieur au total.
2. Sélectionner le mode et, en Mobile Money, l’opérateur. Demander le numéro du payeur dans le format accepté par l’environnement Moko. Le champ `telephone` sert aussi à l’identification ou à la création du client dans le parcours de vente actuel. Le contrat ne propose pas de numéro payeur distinct.
3. Appeler l’estimation des frais et afficher le détail avant le bouton de confirmation. Recalculer l’estimation si le montant, l’opérateur ou la devise change.
4. Envoyer la vente avec **le montant net**, puis afficher le montant débité et la référence PayIn renvoyés par l’API. Désactiver le bouton pendant l’envoi pour empêcher un double clic.
5. Afficher le solde de la vente séparément. Le PayOut est planifié par le serveur. La réponse de vente ne confirme pas que le marchand a déjà reçu les fonds.

## Estimer les frais

`GET /api/MokoAfrika/fees/estimate?amount=3000&method=mpesa&currency=CDF`

| Paramètre | Valeur |
| --- | --- |
| `amount` | Montant net payé sur la vente, en unités de la devise |
| `method` | `mpesa`, `orange`, `airtel`, `africell` ou `card`, selon les méthodes actives |
| `currency` | Devise du montant, par exemple `CDF`. Transmettre la même devise dans la vente |

`GET /api/MokoAfrika/fees` fournit la grille active. L’API recalcule les frais lors de la vente. L’estimation sert à l’affichage et ne réserve aucun tarif.

| Champ de la réponse | Usage |
| --- | --- |
| `montantNet` | Montant affecté au règlement de la vente |
| `fraisCollecte` | Frais PayIn, TVA comprise lorsqu’elle est ajoutée par la configuration |
| `fraisDecaissement` | Frais PayOut pris en charge par le client |
| `fraisTva` | Part de TVA déjà comprise dans `fraisCollecte`. Ne pas l’ajouter une deuxième fois |
| `montantCollecte` | Total demandé au client, net + frais PayIn + frais PayOut |
| `devise` | Devise des montants affichés |

Exemple illustratif pour une vente de **10 000 CDF** et un acompte de **3 000 CDF**. Avec **75 CDF** de frais PayIn et **60 CDF** de frais PayOut, l’écran affiche **3 135 CDF à payer**. La vente est créditée de **3 000 CDF**, le solde reste de **7 000 CDF** et l’API planifie un PayOut de **3 000 CDF**. Utiliser les frais retournés par l’API pour chaque paiement.

## Enregistrer la vente

`POST /api/Vente/enregistrer` avec `Content-Type: application/json`. Utiliser cette route pour recevoir le bloc `paiementElectronique`. Les variantes `enregistrer-alternative` et `enregistrer-sp` ne renvoient pas ce bloc.

Exemple d’acompte Mobile Money. Remplacer les identifiants et les coordonnées fictives par les valeurs de la session et du ticket.

```json
{
  "idClient": 42,
  "idSite": 7,
  "idUtilisateur": 18,
  "telephone": "243000000000",
  "dateCommande": "2026-11-22T09:15:00Z",
  "statutCommande": "EN ATTENTE",
  "datePaiement": "2026-11-22T09:15:00Z",
  "modePaiement": "Mobile Money",
  "method": "mpesa",
  "devisePaiement": "CDF",
  "montant": 3000,
  "referencePaiement": "FAC-EXEMPLE-001",
  "statutPaiement": "PARTIEL",
  "typeTransaction": 1,
  "libellePaiement": "Acompte pour la facture FAC-EXEMPLE-001",
  "lignesCommandes": [
    {
      "idStock": 101,
      "quantite": 1,
      "prixUnitaire": 10000,
      "tva": 0,
      "remise": 0
    }
  ]
}
```

- **Mobile Money.** Envoyer `modePaiement: "Mobile Money"` et renseigner explicitement `method` avec le code opérateur utilisé pour l’estimation.
- **Carte bancaire.** Envoyer `modePaiement: "Carte Bancaire"` et utiliser `card` pour l’estimation. Le modèle de vente n’expose ni données de carte ni URL de redirection. La saisie de carte et l’authentification bancaire restent à valider avec le parcours Moko en sandbox avant activation à la caisse.
- **Paiement intégral.** Envoyer le total net dans `montant`, `statutPaiement: "COMPLETED"`, `statutCommande: "VALIDEE"` et `typeTransaction: 3`. Pour l’acompte, envoyer `montant` net, `PARTIEL`, `EN ATTENTE` et `typeTransaction: 1`.
- **Montants.** Envoyer des nombres JSON. Utiliser la même devise et la même unité pour les prix des lignes, le montant de la vente et l’estimation. L’API actuelle soustrait `remise` en tant que montant par ligne. Plusieurs écrans Flutter transmettent encore un pourcentage. Les tickets remisés doivent être vérifiés de bout en bout avant activation sur ces écrans.
- **Références.** `referencePaiement` dans la demande est la référence locale du ticket. Retenir `paiementElectronique.referencePayIn` dans la réponse pour le suivi Moko. La référence locale ne garantit pas l’idempotence côté API.

Exemple de réponse HTTP 200.

```json
{
  "success": true,
  "message": "Vente enregistrée avec succès",
  "timestamp": "2026-11-22T09:15:08Z",
  "methodePaiement": null,
  "paiementElectronique": {
    "referencePayIn": "MOKO_20261122091500_1234",
    "montantNet": 3000,
    "fraisCollecte": 75,
    "fraisDecaissement": 60,
    "montantCollecte": 3135
  }
}
```

Le bloc `paiementElectronique` est nul pour une vente sans Moko. Pour une vente Moko, il indique les montants et la référence côté API. La confirmation finale du débit par le prestataire et la reprise après incident restent à valider en sandbox.

## Flutter

Placer les appels dans la couche API ou dans un repository. L’exemple utilise `package:http`, déjà présent dans Mombongo. Passer l’URL configurée et le JWT de la session, sans les journaliser.

```dart
import 'dart:convert';
import 'package:http/http.dart' as http;

Future<http.Response> estimerFraisMoko({
  required String apiBase,
  required String jwt,
  required num montantNet,
  required String method,
  required String devise,
}) {
  final uri = Uri.parse('$apiBase/api/MokoAfrika/fees/estimate').replace(
    queryParameters: {
      'amount': montantNet.toString(),
      'method': method,
      'currency': devise,
    },
  );
  return http.get(uri, headers: {'Authorization': 'Bearer $jwt'});
}

Future<http.Response> enregistrerVenteMoko({
  required String apiBase,
  required String jwt,
  required Map<String, dynamic> vente,
}) {
  return http.post(
    Uri.parse('$apiBase/api/Vente/enregistrer'),
    headers: {
      'Authorization': 'Bearer $jwt',
      'Content-Type': 'application/json',
    },
    body: jsonEncode(vente),
  );
}
```

Décoder l’objet JSON en cas de réponse exploitable et lire `paiementElectronique` après HTTP 200 et `success: true`. Dans le POS, utiliser la référence renvoyée dans ce bloc pour le reçu ou le suivi. Le dépôt Flutter existant peut utiliser la référence locale du ticket et mettre une vente en file hors ligne après une perte réseau. Pour Moko, prévoir un chemin connecté sans mise en file ni relance automatique du POST. [Dépôt des ventes Flutter](../../mombongo_mobile/lib/repositories/vente_repository.dart)

## Vue.js

Exemple Vue 3 avec Vite et TypeScript. Définir `VITE_API_BASE_URL` dans la configuration de chaque environnement et brancher le JWT depuis le service d’authentification. Si le frontend et l’API ont des origines différentes, configurer l’origine du frontend côté serveur ou proxy.

```ts
type MethodeMoko = 'mpesa' | 'orange' | 'airtel' | 'africell' | 'card'

const apiBase = import.meta.env.VITE_API_BASE_URL.replace(/\/$/, '')

export function estimerFraisMoko(
  jwt: string, montantNet: number, method: MethodeMoko, devise: string,
): Promise<Response> {
  const query = new URLSearchParams({
    amount: String(montantNet), method, currency: devise,
  })
  return fetch(`${apiBase}/api/MokoAfrika/fees/estimate?${query}`, {
    headers: { Authorization: `Bearer ${jwt}` },
  })
}

export function enregistrerVenteMoko(
  jwt: string, vente: Record<string, unknown>,
): Promise<Response> {
  return fetch(`${apiBase}/api/Vente/enregistrer`, {
    method: 'POST',
    headers: {
      Authorization: `Bearer ${jwt}`,
      'Content-Type': 'application/json',
    },
    body: JSON.stringify(vente),
  })
}
```

Dans le composant, utiliser un état d’envoi pour désactiver la confirmation, puis vérifier `response.ok` et `success` avant d’afficher le résultat. Garder le traitement des réponses et des erreurs dans le service ou le composable de paiement.

## Gérer les erreurs et les coupures

| Situation | Comportement frontend |
| --- | --- |
| Validation locale ou API échouée avant envoi à Moko | Corriger la donnée indiquée. Les erreurs peuvent être un objet de validation, un objet avec `message` ou du texte |
| HTTP 401 | Renouveler la session ou demander une reconnexion. Éviter le rejeu automatique de la vente |
| HTTP 403 | Indiquer que l’accès est refusé |
| Perte de réseau, délai dépassé ou erreur serveur après soumission | Afficher « Paiement à vérifier », conserver la référence du ticket et la référence PayIn si elle est connue, puis transmettre le dossier pour rapprochement. Éviter de renvoyer la vente automatiquement |
| Vente enregistrée, PayOut en cours | Afficher la vente enregistrée et traiter le suivi du reversement séparément |

Les routes manuelles `POST /api/MokoAfrika/payin` et `POST /api/MokoAfrika/payout` sont réservées aux comptes habilités. La caisse utilise `POST /api/Vente/enregistrer`. Les callbacks sont traités par l’API et le PayOut est planifié côté serveur.

## Consulter le statut d’un PayIn

Appeler `GET /api/MokoAfrika/status/{reference}` avec le JWT et la référence PayIn encodée dans l’URL, issue de `paiementElectronique.referencePayIn`. Si seule la référence du ticket est disponible, transmettre le dossier pour rapprochement.

Mombongo renvoie une enveloppe JSON contenant `httpStatusCode`, `isSuccessStatusCode`, `rawBody` (texte brut) et `parsedBody` (JSON de la passerelle, ou `null` si le corps ne peut pas être décodé en JSON). Le code HTTP et `isSuccessStatusCode` décrivent le résultat de la requête de consultation. Cette route consulte la passerelle sans finaliser la vente. [Contrôleur](../Controllers/MokoAfrikaController.cs) · [Service](../Services/MokoAfrikaService.cs)

Mombongo envoie `action: "verify"` à la passerelle. Pour une consultation réussie, lire `parsedBody.Trans_Status` pour connaître l’état du paiement. Le champ `parsedBody.Status` indique le résultat de la recherche de la transaction. [Documentation Moko Afrika — Verify](https://docs.gofreshpay.com/en/mobile-money/verify)

| `Trans_Status` documenté pour `verify` | Interprétation pour l’interface |
| --- | --- |
| `Successful` | Débit confirmé par la passerelle. Afficher la vente comme enregistrée uniquement après confirmation de son enregistrement par Mombongo. |
| `Pending` | Paiement en cours. Conserver la référence PayIn pour le suivi. |
| `Failed` | Paiement échoué ou refusé. Afficher « Paiement échoué ». Un motif précis, comme « Solde insuffisant », exige une indication confirmée de l’opérateur dans la réponse. |

Un HTTP 408 accompagné de `action not recognized by the system` signale un rejet de la commande par la passerelle. Dans ce cas, afficher « Paiement à vérifier », conserver la référence PayIn et éviter toute resoumission automatique de la vente.

### Annulation par le client sur son téléphone

Le référentiel Mobile Money ne spécifie ni statut d’annulation distinct ni format de réponse dédié. `CANCELLED` est documenté pour la consultation du paiement par carte en checkout hébergé. Pour le PayIn mobile, si la réponse indique `Failed`, afficher « Paiement échoué ». Si la consultation échoue, si `parsedBody` est absent ou si le statut est absent ou inconnu, afficher « Paiement à vérifier », conserver les références et éviter toute resoumission automatique de la vente. Le libellé « Paiement annulé » nécessite un signal d’annulation confirmé pour l’opérateur concerné. [Statuts du checkout carte](https://docs.gofreshpay.com/en/references/response-codes)

## Recette sandbox

- Vérifier un paiement intégral et un acompte sur un opérateur activé. Comparer l’estimation, le débit client, la référence PayIn, le montant payé et le solde.
- Vérifier que le marchand reçoit le montant net et que les deux frais figurent dans le montant demandé au client.
- Couper le réseau après la soumission et vérifier que le frontend conserve le ticket sans relancer automatiquement le POST, y compris après reconnexion.
- Vérifier un refus de paiement, un JWT expiré et un ticket avec remise avant activation du parcours correspondant.
- Consulter un PayIn avec sa référence et vérifier que la passerelle accepte `verify`. Refaire la consultation après un refus pour solde insuffisant et relever `Trans_Status` et `Trans_Status_Description` si présents.
- Annuler la demande de débit sur le téléphone pour chaque opérateur activé. Interroger la route avec la référence PayIn et relever le code HTTP, ainsi que le nom, la valeur et l’emplacement du champ de statut dans `parsedBody`. Comparer avec un refus et une demande laissée sans réponse pour vérifier si l’annulation est identifiable. Ajouter au guide un exemple anonymisé de la réponse observée.
- Vérifier séparément la confirmation finale du débit, les notifications tardives, le suivi du PayOut et le parcours carte.

[Documentation technique Moko dans MombongoAPI](integration-moko-afrika.md)
