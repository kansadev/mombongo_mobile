Notes de mise à jour - Mombongo

Version 1.0.1 (build 15) - Novembre 2026

Nouvelles fonctionnalités et améliorations
- Paiement Mobile Money dans la caisse : sélection de l'opérateur, saisie du numéro du payeur et estimation des frais avant validation.
- Suivi du PayIn après l'envoi de la vente : l'application consulte le statut Moko et affiche la confirmation ou l'échec communiqué par la passerelle.
- En cas d'indisponibilité de la consultation, l'écran indique clairement que la confirmation est impossible, conserve les références du ticket et du PayIn, et évite de soumettre à nouveau la même vente.
- Ajout des informations de paiement électronique disponibles (référence PayIn et montants) sur l'écran de résultat et le reçu.
- Utilisation d'une police de secours locale pour éviter l'exception de chargement des polices lorsque le téléchargement runtime est désactivé.

Notes importantes
- Une réponse HTTP 408 « Invalid Transaction Channel » ne confirme ni un débit réussi ni une annulation. Le paiement doit être rapproché avec les références affichées ; ne pas relancer la vente avant vérification.
- Le parcours Carte bancaire reste désactivé jusqu'à validation en environnement sandbox.

 Version 1.0.0 - Mars 2026

Nouvelles fonctionnalités

1. Gestion des approvisionnements
- Création d'approvisionnements : Possibilité de créer de nouveaux approvisionnements avec sélection d'article, quantité et provenance
- Historique des approvisionnements : Consultation de l'historique des approvisionnements par site avec pagination
- Modification des approvisionnements : Possibilité de modifier la quantité et la provenance d'un approvisionnement existant

2. Améliorations de l'interface
- Nouvel écran d'historique : Ajout d'un écran dédié à l'historique des approvisionnements dans la section Gestion des Stocks
- Navigation améliorée : Accès rapide depuis le tableau de bord Gestion des Stocks

Corrections de bugs
- Correction de l'affichage des prix de vente dans les formulaires
- Amélioration de la gestion des dates d'expiration

Notes techniques
- Les approvisionnements sont automatiquement enregistrés lors de la mise à jour du stock
- La provenance est "Approvisionnement direct" mais peut être modifiée

Comment utiliser les nouvelles fonctionnalités

Créer un nouvel approvisionnement
1. Allez dans Gestion des Stocks → Historique Approvis.
2. Appuyez sur le bouton + ou Ajouter
3. Sélectionnez l'article dans la liste déroulante
4. Entrez la quantité approvisionnée
5. Spécifiez la provenance (fournisseur, entrepôt, etc.)
6. Appuyez sur Créer

Consulter l'historique
1. Allez dans Gestion des Stocks → Historique Approvis.
2. Parcourez la liste des approvisionnements
3. Utilisez la pagination pour voir plus d'entrées

Mettre à jour le stock (Approvisionnement direct)
1. Allez dans Gestion des Stocks → Approvis.
2. Recherchez l'article souhaité
3. Ajustez la quantité à ajouter
4. Appuyez sur Enregistrer



Support
Pour toute question ou problème, contactez le support technique.
