# Jour 55/60 — GitOps avec ArgoCD : Git devient la seule source de vérité

> Ce projet utilise **trois dépôts**, comme en entreprise :
>
> | Dépôt | Contenu | Qui le modifie ? |
> |---|---|---|
> | 🏗️ [`django-production-grade-infrastructure-aws`](https://github.com/ndongchrist/django-production-grade-infrastructure-aws) | Terraform : réseau, cluster EKS, ECR **et ArgoCD** | L'équipe plateforme |
> | 🐍 [`django-production-grade-app-aws`](https://github.com/ndongchrist/django-production-grade-app-aws) | Le code Django, le Dockerfile, le pipeline qui construit l'image | Les développeurs |
> | 📦 [`django-production-grade-gitops-aws`](https://github.com/ndongchrist/django-production-grade-gitops-aws) (**ce dépôt**) | **Ce qui doit tourner** dans le cluster : chart Helm, réglages dev et prod, applications ArgoCD | Le pipeline (automatiquement) et les relecteurs (pour la prod) |

> ℹ️ **Mise à jour jour 56** : ArgoCD est maintenant accessible sur `https://argocd.devops60.nupxia.com`.
> L'accès de secours devient `kubectl -n argocd port-forward svc/argocd-server 8080:80`, puis **http**://localhost:8080.

## 🎯 Objectif

Jusqu'au jour 54, c'est **GitHub Actions qui déployait** dans le cluster avec `helm upgrade`.
Aujourd'hui, on inverse la logique : **ArgoCD, installé dans le cluster, lit Git et applique lui-même les changements.**

À la fin de ce TP :

- ArgoCD est installé par **Terraform**, comme le reste de la plateforme ;
- un `git push` sur l'application met à jour la **dev automatiquement** ;
- la **prod** est mise à jour **uniquement en fusionnant une pull request** ;
- toute modification faite « à la main » dans le cluster est **annulée automatiquement** ;
- revenir en arrière = un simple `git revert`.

⏱️ Durée : environ 2 h 30 · 💰 Coût : celui du cluster EKS (≈ 0,25 à 0,35 $/heure) + 2 load balancers. Pense au [nettoyage](#-nettoyage--dans-cet-ordre-) !

---

## 1. Comprendre le GitOps en 3 minutes

### L'analogie du chef cuisinier

- **Git**, c'est **le livre de recettes officiel**. Ce qui est écrit dedans fait foi.
- **ArgoCD**, c'est **un chef** qui, toutes les minutes, compare chaque plat à la recette.
  - Si la recette change, il refait le plat.
  - Si quelqu'un a ajouté du sel en cachette, il refait le plat **selon la recette**.
- Pour changer un plat, on ne va pas en cuisine : **on modifie la recette**, et c'est relu avant d'être accepté.

### Avant / après

| | Jour 54 — mode « push » | Jour 55 — mode « pull » (GitOps) |
|---|---|---|
| Qui déploie ? | GitHub Actions, depuis l'extérieur | ArgoCD, depuis **l'intérieur** du cluster |
| Le pipeline a-t-il accès au cluster ? | Oui (access entry EKS) | **Non, plus aucun accès** 🔐 |
| Comment savoir ce qui tourne en prod ? | Lire les logs du pipeline | **Lire un fichier dans Git** |
| Quelqu'un modifie le cluster à la main | La modification reste, personne ne le sait | ArgoCD la **détecte et l'annule** |
| Revenir en arrière | `helm rollback` | `git revert` |
| Valider la prod | Bouton d'approbation GitHub | **Pull request relue** dans le dépôt GitOps |

> 💡 **Pourquoi c'est plus sûr ?** Avant, une fuite des accès de GitHub Actions donnait accès au cluster.
> Maintenant, GitHub Actions n'a **plus aucun droit** sur le cluster : il peut seulement pousser une image dans ECR
> et écrire dans un dépôt Git. Tout changement laisse une trace (un commit) et peut être relu.

### Le parcours d'une nouvelle version

```
 👩‍💻 git push (dépôt app)
        │
        ▼
 ┌──────────── GitHub Actions (dépôt app) ────────────┐
 │ 1. Tests  →  2. Build → ECR                        │
 │ 3. Commit dans GitOps : environments/dev  (tag)    │──┐
 │ 4. Pull request GitOps : environments/prod (tag)   │  │
 └────────────────────────────────────────────────────┘  │
                                                         ▼
                                   📦 dépôt GitOps (ce dépôt)
                                         │            │
                         (automatique)   │            │  (après fusion de la PR)
                                         ▼            ▼
                              ┌──── ArgoCD (dans le cluster EKS) ────┐
                              │  lit Git toutes les minutes           │
                              │  django-dev  ──►  namespace django-dev │
                              │  django-prod ──►  namespace django-prod│
                              └───────────────────────────────────────┘
```

### Le vocabulaire d'ArgoCD

| Terme | Signification |
|---|---|
| **Application** | « Ce dossier de Git doit tourner dans ce namespace. » Une application par environnement |
| **AppProject** | Un périmètre de sécurité : quels dépôts et quels namespaces une application a le droit d'utiliser |
| **Sync** (synchronisation) | ArgoCD applique dans le cluster ce qui est écrit dans Git |
| **Synced / OutOfSync** | Le cluster correspond / ne correspond pas à Git |
| **Healthy / Progressing / Degraded** | L'application fonctionne / démarre / est en panne |
| **Self-heal** | ArgoCD annule les modifications faites à la main dans le cluster |
| **Prune** | ArgoCD supprime du cluster ce qui a été supprimé de Git |
| **App of Apps** | Une application « racine » qui crée les autres applications |

---

## 2. Ce dépôt

```
django-production-grade-gitops-aws/
├── charts/
│   └── django-app/            # le chart Helm du jour 54, déplacé ici
├── environments/
│   ├── dev/values.yaml        # réglages de la dev  (le tag est mis à jour automatiquement)
│   └── prod/values.yaml       # réglages de la prod (le tag est mis à jour par pull request)
├── argocd/
│   ├── root.yaml              # l'application racine : la SEULE appliquée à la main
│   └── apps/
│       ├── project.yaml       # le projet "django" (sécurité)
│       ├── django-dev.yaml    # l'application dev
│       └── django-prod.yaml   # l'application prod
└── .github/workflows/
    └── validate.yml           # vérifie le chart à chaque pull request
```

> 💡 **Pourquoi le chart a-t-il quitté le dépôt de l'application ?** Le chart décrit **comment** l'application tourne
> dans le cluster. Ici, tout ce qui concerne le déploiement vit au même endroit, et le dépôt de l'application
> ne contient plus que du code. Une seule question à se poser : « Je veux changer ce qui tourne ? → dépôt GitOps. »

---

## ✅ Prérequis

- Le cluster du dépôt infrastructure, la variable `AWS_DEPLOY_ROLE_ARN` et le rôle `github-actions-deploy` (jours 50 à 54)
- `kubectl`, `helm` et `terraform` installés, AWS CLI configurée
- Un compte GitHub avec les **trois** dépôts publics (crée `django-production-grade-gitops-aws` vide si ce n'est pas fait)

---

## Étape 1 — Installer ArgoCD avec Terraform 🏗️

*Dans le dépôt `django-production-grade-infrastructure-aws`.*

ArgoCD fait partie de la **plateforme**, comme le VPC ou le cluster. Il est donc installé par Terraform.
Trois changements dans le dossier `infra/` :

| Fichier | Changement |
|---|---|
| `versions.tf` | Ajout du **provider Helm**, qui se connecte au cluster EKS créé dans le même projet |
| `argocd.tf` | 🆕 Une ressource `helm_release` qui installe le chart officiel `argo-cd` (version 10.20.4 = ArgoCD v3.6.4) |
| `argocd-values.yaml` | 🆕 Une installation **légère** : pas de Dex ni de notifications, interface non exposée sur Internet, petites ressources |
| `variables.tf` / `outputs.tf` | La version du chart, et deux commandes utiles pour se connecter |

Le point clé de `versions.tf` :

```hcl
provider "helm" {
  kubernetes = {
    host                   = module.eks.cluster_endpoint
    cluster_ca_certificate = base64decode(module.eks.cluster_certificate_authority_data)
    exec = {
      api_version = "client.authentication.k8s.io/v1beta1"
      command     = "aws"
      args        = ["eks", "get-token", "--cluster-name", module.eks.cluster_name, "--region", var.region]
    }
  }
}
```

> 💡 Pas de fichier kubeconfig : à chaque exécution, Terraform demande un jeton temporaire à AWS (`aws eks get-token`).
> Attention à la syntaxe : depuis la version 3 du provider Helm, on écrit `kubernetes = { ... }` (avec un **=**).
> Beaucoup de tutoriels utilisent encore l'ancienne syntaxe `kubernetes { ... }`, qui ne fonctionne plus.

Lance :

```bash
cd infra
terraform init -upgrade   # télécharge le nouveau provider Helm
terraform plan            # 1 seule ressource à ajouter : helm_release.argocd (si ton cluster existe déjà)
terraform apply
```

Vérifie :

```bash
kubectl get pods -n argocd
```

Tu dois voir 5 pods `Running` : `application-controller`, `applicationset-controller`, `redis`, `repo-server`, `server`.

### Ouvrir l'interface d'ArgoCD

```bash
# 1. Le mot de passe initial de l'utilisateur "admin"
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo

# 2. Le tunnel vers l'interface (laisse ce terminal ouvert)
kubectl -n argocd port-forward svc/argocd-server 8080:443
```

Ouvre **https://localhost:8080**. Le navigateur affiche un avertissement de sécurité (certificat auto-signé) :
c'est normal en local, clique sur « Avancé » puis « Continuer ». Connecte-toi avec `admin` et le mot de passe.

> 🔐 L'interface n'est **pas exposée sur Internet** : on y accède uniquement par le tunnel `port-forward`.
> On lui donnera une vraie adresse HTTPS au jour 56.

---

## Étape 2 — Préparer ce dépôt GitOps 📦

1. Copie le contenu de ce dossier dans ton dépôt `django-production-grade-gitops-aws`.
2. Dans `environments/dev/values.yaml` **et** `environments/prod/values.yaml`, remplace `ACCOUNT_ID`
   par ton numéro de compte AWS (12 chiffres) :
   ```bash
   aws sts get-caller-identity --query Account --output text
   ```
3. Si ton nom d'utilisateur GitHub n'est pas `ndongchrist`, remplace-le dans les quatre fichiers de `argocd/`.
4. Pousse :
   ```bash
   git add . && git commit -m "Jour 55 : dépôt GitOps" && git push
   ```

### Comprendre les fichiers ArgoCD

**`argocd/apps/django-dev.yaml`** (la prod est identique, avec `prod` à la place de `dev`) :

```yaml
spec:
  project: django
  source:
    repoURL: https://github.com/ndongchrist/django-production-grade-gitops-aws.git
    targetRevision: main                 # la branche surveillée
    path: charts/django-app              # le chart à déployer
    helm:
      releaseName: django-app            # les ressources gardent le nom "django-app"
      valueFiles:
        - ../../environments/dev/values.yaml   # les réglages de la dev
  destination:
    namespace: django-dev                # où déployer
  syncPolicy:
    automated:
      prune: true      # supprime du cluster ce qui a été supprimé de Git
      selfHeal: true   # annule les modifications faites à la main
    syncOptions:
      - CreateNamespace=true
```

En une phrase : **« Prends le chart `charts/django-app`, avec les réglages de la dev, et fais-le tourner dans `django-dev`. Pour toujours. »**

**`argocd/apps/project.yaml`** limite ce que ces applications peuvent faire :
lire **uniquement** ce dépôt, et déployer **uniquement** dans `django-dev` et `django-prod`.
Même si quelqu'un modifiait une application pour viser `kube-system`, ArgoCD refuserait.

**`argocd/root.yaml`** est l'application « racine » : elle surveille le dossier `argocd/apps/`
et crée le projet et les deux applications. C'est le pattern **App of Apps** : ajouter un fichier dans `argocd/apps/`
suffit pour qu'ArgoCD gère une nouvelle application.

> 💡 L'annotation `argocd.argoproj.io/sync-wave: "-1"` sur le projet garantit qu'il est créé **avant**
> les applications qui l'utilisent.

---

## Étape 3 — Donner au pipeline le droit d'écrire ici 🔑

Le pipeline de l'application doit pouvoir **pousser un commit** et **ouvrir une pull request** dans ce dépôt.
On lui crée un jeton **limité à ce seul dépôt**.

1. GitHub → ta photo de profil → **Settings** → **Developer settings** → **Personal access tokens** → **Fine-grained tokens** → **Generate new token**
2. **Token name** : `gitops-writer` · **Expiration** : 90 jours
3. **Repository access** : **Only select repositories** → `django-production-grade-gitops-aws`
4. **Permissions** → **Repository permissions** :
   - **Contents** : `Read and write`
   - **Pull requests** : `Read and write`
5. **Generate token**, puis **copie-le** (il ne sera plus affiché)
6. Dans le dépôt **`django-production-grade-app-aws`** : **Settings** → **Secrets and variables** → **Actions** → onglet **Secrets** → **New repository secret**
   - **Name** : `GITOPS_TOKEN`
   - **Secret** : le jeton

> 🔐 Cette fois, c'est bien un **secret** (et pas une variable) : contrairement à un ARN de rôle, ce jeton donne des droits.
> Il est limité à **un dépôt** et **deux permissions**, et il expire. En entreprise, on utilise souvent une **GitHub App**
> à la place, pour ne pas dépendre du compte d'une personne.

---

## Étape 4 — Retirer au pipeline ses accès au cluster 🔐

Le pipeline ne déploie plus : il n'a donc **plus besoin** d'accéder au cluster. On applique le **moindre privilège**.

1. **EKS** → **Clusters** → `devops60-eks` → onglet **Access** → sélectionne l'access entry du rôle `github-actions-deploy` → **Delete**
2. **IAM** → **Roles** → `github-actions-deploy` :
   - onglet **Permissions** → politique `deploy-django` → **Edit** → colle le nouveau `iam-deploy-policy.json`
     du dépôt de l'application (l'autorisation `eks:DescribeCluster` a disparu, il ne reste que ECR)
   - onglet **Trust relationships** → **Edit trust policy** → colle le nouveau `iam-trust-policy.json`
     (la ligne `environment:production` a disparu : l'approbation se fait maintenant par pull request)
3. Remplace `ACCOUNT_ID` dans les deux politiques.
4. Dans le dépôt de l'application, tu peux supprimer l'environnement GitHub `production` (**Settings** → **Environments**) : il ne sert plus.

---

## Étape 5 — Faire le ménage du jour 54 🧹

Les releases Helm du jour 54 ont été installées par le pipeline. On les supprime pour laisser ArgoCD repartir de zéro :

```bash
helm uninstall django-app -n django-dev
helm uninstall django-app -n django-prod
kubectl delete namespace django-dev django-prod
```

> 💡 ArgoCD recréera les namespaces lui-même (`CreateNamespace=true`).
> Règle à retenir : **une ressource est gérée par un seul outil**. À partir d'aujourd'hui, c'est ArgoCD.

---

## Étape 6 — Le nouveau pipeline de l'application 🐍

*Dans le dépôt `django-production-grade-app-aws`.*

Le dossier `chart/` a disparu (il est maintenant ici), et le pipeline `.github/workflows/ci-cd.yml` a quatre jobs :

| Job | Ce qu'il fait | A-t-il accès au cluster ? |
|---|---|---|
| **1. Tests** | `python manage.py test` | Non |
| **2. Build** | Construit l'image et la pousse dans ECR (étiquette = SHA du commit) | Non (ECR seulement) |
| **3. DEV** | Écrit le nouveau tag dans `environments/dev/values.yaml` et **pousse directement** sur `main` | Non (Git seulement) |
| **4. PROD** | Écrit le nouveau tag dans `environments/prod/values.yaml` sur une branche, et **ouvre une pull request** | Non (Git seulement) |

La ligne qui fait tout le travail :

```bash
yq -i '.image.tag = strenv(TAG)' environments/dev/values.yaml
```

`yq` est l'équivalent de `jq` pour le YAML : il modifie **uniquement** la ligne `tag`, sans toucher au reste du fichier ni aux commentaires.
Chaque commit automatique ne change donc **qu'une seule ligne** : facile à relire, facile à annuler.

Deux détails « pro » :
- si une promotion plus ancienne attend encore, elle est **fermée automatiquement** : il n'y a jamais qu'une seule version en attente pour la prod ;
- si la dev ou la prod utilisent déjà cette image, le pipeline ne crée **ni commit ni pull request vides**.

Pousse le pipeline :

```bash
git add . && git commit -m "Jour 55 : pipeline GitOps" && git push
```

Dans l'onglet **Actions** du dépôt de l'application, les 4 jobs passent au vert. Ensuite :
- dans **ce** dépôt, un commit `dev: django-app abc1234` est apparu sur `main` ;
- une pull request **« 🚀 Prod : django-app abc1234 »** est ouverte.

> ⚠️ **Ne fusionne pas encore la pull request** : on la garde pour l'étape 8.

---

## Étape 7 — Le grand moment : brancher ArgoCD sur Git 🚀

Une seule commande, **une seule fois** dans la vie du cluster :

```bash
kubectl apply -f argocd/root.yaml
```

Va dans l'interface d'ArgoCD et regarde ce qui se passe, en direct :

1. L'application `root` apparaît, puis crée `django-dev` et `django-prod`
2. `django-dev` passe de **OutOfSync** à **Synced**, puis de **Progressing** à **Healthy**
3. `django-prod` est créée, mais son tag est encore vide (la pull request n'est pas fusionnée) : Kubernetes ne trouve pas l'image,
   et l'application reste **Progressing**, puis passe **Degraded**. C'est normal, on la répare à l'étape suivante.

Clique sur `django-dev` : ArgoCD dessine l'arbre des ressources (Service → Deployment → ReplicaSet → Pod).

Ouvre la dev :

```bash
kubectl get svc django-app -n django-dev
```

La page affiche **DEV** et la version du commit.

---

## Étape 8 — Promouvoir en production par pull request ✅

1. Ouvre la pull request « 🚀 Prod : django-app abc1234 » dans ce dépôt
2. Regarde l'onglet **Files changed** : **une seule ligne** change, le tag de l'image
3. Le check **« Valider la configuration »** vérifie que le chart produit un YAML valide pour la dev et la prod
4. Coche la liste de contrôle, puis **Merge pull request**

Dans la minute qui suit, `django-prod` passe à **Synced** et **Healthy**, avec 3 pods :

```bash
kubectl get pods -n django-prod
kubectl get svc django-app -n django-prod
```

> 🧠 **Ce qui vient de se passer** : personne n'a lancé de commande de déploiement.
> Quelqu'un a **relu et accepté un changement dans Git**, et le cluster s'est aligné tout seul.
> L'historique des déploiements en prod, c'est maintenant l'historique des pull requests fusionnées.

---

## 🎬 Démo 1 — Livrer une nouvelle version

Dans le dépôt de l'application, modifie le titre dans `app/core/views.py` **et** dans `app/core/tests.py`, puis pousse.

- Environ 1 minute après la fin du pipeline, la **dev** affiche le nouveau titre
- Une nouvelle pull request de promotion est ouverte (et l'ancienne, si elle existait, est fermée)
- Tu fusionnes → la **prod** est mise à jour

> ⏱️ ArgoCD vérifie Git **toutes les 60 à 75 secondes** (réglages `timeout.reconciliation` et `timeout.reconciliation.jitter` dans `argocd-values.yaml`).
> Pressé ? Bouton **Refresh** dans l'interface.

## 🩹 Démo 2 — Le self-heal : ArgoCD annule les modifications manuelles

Quelqu'un « dépanne » la prod à la main, sans passer par Git :

```bash
kubectl scale deployment django-app -n django-prod --replicas=1
kubectl get pods -n django-prod -w
```

En quelques secondes, ArgoCD détecte l'écart (**OutOfSync**) et **remet 3 pods**, comme écrit dans Git.

Même chose si on supprime une ressource :

```bash
kubectl delete svc django-app -n django-dev
```

ArgoCD la recrée. ⚠️ Comme c'est un Service `LoadBalancer`, AWS crée un **nouveau** load balancer : l'adresse de la dev change.

> 🧠 **La leçon** : dans un cluster GitOps, `kubectl edit` ou `kubectl scale` ne servent qu'à **observer** ou à
> **dépanner en urgence**. Toute modification durable passe par Git.

## ⏪ Démo 3 — Revenir en arrière avec `git revert`

La dernière version en prod a un bug ? Dans **ce** dépôt :

```bash
git pull
git log --oneline -5 -- environments/prod/values.yaml   # repère le commit de fusion de la promotion
git revert -m 1 <SHA_DU_COMMIT_DE_FUSION>               # -m 1 : on annule une fusion de pull request
git push
```

> ⚠️ Si tu as fusionné avec **« Squash and merge »**, il n'y a pas de commit de fusion : lance `git revert <SHA>` sans `-m 1`.

Dans la minute, la prod revient à la version précédente. Et l'historique Git garde la trace :
**qui** a annulé, **quand**, et **pourquoi** (le message du commit).

> 💡 Bonne pratique : en équipe, même un retour en arrière passe par une pull request.
> GitHub propose d'ailleurs un bouton **Revert** sur chaque pull request fusionnée.

## 🧪 Démo 4 — Une configuration cassée ne passe pas

Ouvre une pull request dans ce dépôt qui supprime la ligne `repository:` de `environments/prod/values.yaml`.
Le check **« Valider la configuration »** échoue : le chart refuse de produire un YAML sans image (le garde-fou `required` du jour 54).
Les erreurs de configuration sont arrêtées **avant** d'atteindre le cluster.

---

## 🛠️ Erreurs fréquentes

| Erreur | Cause | Solution |
|---|---|---|
| `terraform plan` : `Unsupported block type "kubernetes"` | Ancienne syntaxe du provider Helm | Écris `kubernetes = { ... }` et `exec = { ... }`, avec un `=` |
| `terraform apply` : `Kubernetes cluster unreachable` | Le cluster n'existe pas encore, ou AWS CLI non configurée | Vérifie `aws sts get-caller-identity`, puis relance l'apply |
| Pods ArgoCD ou Django en `Pending` | Pas assez de place sur les nœuds `t3.small` | `kubectl describe pod` ; passe `node_desired_size` à 3 dans `variables.tf` |
| Pipeline, job 3 ou 4 : `Repository not found` / `403` | Secret `GITOPS_TOKEN` absent, expiré, ou sans accès à ce dépôt | Recrée le jeton (étape 3) |
| Job 4 : `GraphQL: Resource not accessible by personal access token` | Permission **Pull requests** manquante sur le jeton | Ajoute `Pull requests: Read and write` |
| Application `Unknown` / `ComparisonError` | Mauvais `repoURL`, ou dépôt privé | Vérifie l'URL ; le dépôt doit être public (ou déclaré dans ArgoCD) |
| `application destination ... is not permitted in project` | Le namespace n'est pas autorisé par `project.yaml` | Ajoute-le dans `destinations` |
| Pods en `ImagePullBackOff` | Tag vide, ou `ACCOUNT_ID` non remplacé | Vérifie `environments/<env>/values.yaml` ; le tag doit exister dans ECR |
| L'application reste `OutOfSync` après un push | ArgoCD n'a pas encore relu Git | Attends 1 minute ou clique sur **Refresh** |
| Une application reste bloquée sur **Deleting** pendant le nettoyage | ArgoCD attend que les load balancers AWS soient supprimés | Patiente 1 à 2 minutes ; vérifie avec `kubectl get svc -A` |

## 📝 Exercices

1. **Un environnement de plus** : crée `environments/staging/values.yaml` (2 pods) et `argocd/apps/django-staging.yaml`.
   N'oublie pas d'autoriser le namespace dans `project.yaml`. Pousse : ArgoCD crée tout seul l'application. Pourquoi n'as-tu rien eu à appliquer avec `kubectl` ?
2. **Prod en synchronisation manuelle** : retire `automated:` de `django-prod.yaml`. Fusionne une promotion : que se passe-t-il ?
   Comment déployer, maintenant ? Quels avantages et inconvénients ?
3. **Le prune** : ajoute une ressource dans le chart (par exemple un `ConfigMap`), pousse, puis supprime-la. Vérifie qu'elle disparaît du cluster.
4. **Les droits du pipeline** : dans un job du pipeline de l'application, essaie `aws eks describe-cluster --name devops60-eks`. Pourquoi est-ce refusé ?
5. **Relecture obligatoire** : dans ce dépôt, ajoute un fichier `.github/CODEOWNERS` qui te rend propriétaire de `environments/prod/`,
   puis une règle de protection de branche qui exige ta relecture. Le pipeline peut-il encore pousser directement la dev ?

## 🚀 Pour aller plus loin

| Outil | À quoi il sert |
|---|---|
| **GitHub App** | Remplacer le jeton personnel par une identité dédiée au pipeline |
| **ArgoCD Image Updater** | Laisser ArgoCD détecter lui-même les nouvelles images dans ECR (au lieu du pipeline) |
| **ApplicationSet** | Générer automatiquement une application par environnement, à partir d'un seul modèle |
| **ArgoCD Notifications** | Recevoir un message (Slack, Telegram…) à chaque déploiement |

---

## 🧹 Nettoyage — dans cet ordre !

Les load balancers ont été créés par Kubernetes **pour ArgoCD**. Si on détruit ArgoCD avant eux, ils restent orphelins
et bloquent la suppression du VPC. On supprime donc d'abord l'application racine :

```bash
# 1. Supprime root → qui supprime django-dev et django-prod → qui suppriment leurs Services → les load balancers disparaissent
kubectl delete -f argocd/root.yaml
kubectl get applications -n argocd   # attends qu'il n'y en ait plus (1 à 2 minutes)

# 2. Détruis l'infrastructure (ArgoCD inclus), dans le dépôt infrastructure
cd infra && terraform destroy
```

> 💡 C'est le rôle des `finalizers` présents dans nos applications : supprimer une application ArgoCD
> supprime aussi tout ce qu'elle avait créé dans le cluster.

**Quand tu recrées le cluster** : `terraform apply` (ArgoCD inclus), puis `kubectl apply -f argocd/root.yaml`.
C'est tout : ArgoCD relit Git et recrée la dev et la prod **exactement** dans l'état décrit. C'est l'un des grands avantages du GitOps.

## 🔜 Prochaine étape

Nos applications et l'interface d'ArgoCD n'ont que des adresses techniques en HTTP.
Demain : **un vrai nom de domaine et le HTTPS**, avec un Ingress, cert-manager et Let's Encrypt.
