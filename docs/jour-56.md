# Jour 56/60 — Un vrai nom de domaine et le HTTPS : Gateway API, Envoy Gateway et cert-manager

## 🎯 Objectif

Aujourd'hui, nos applications ont des adresses techniques, en HTTP, qui changent à chaque recréation du cluster :

```
http://a1b2c3d4e5f6-1234567890.eu-west-3.elb.amazonaws.com
```

À la fin de ce TP, elles auront de vraies adresses, en **HTTPS**, avec des certificats **gratuits et renouvelés automatiquement** :

| Adresse | Ce qu'on y trouve |
|---|---|
| `https://devops60.nupxia.com` | L'application en **production** |
| `https://dev.devops60.nupxia.com` | L'application en **développement** |
| `https://argocd.devops60.nupxia.com` | L'interface d'**ArgoCD** |

Et en bonus : **un seul load balancer** pour les trois, au lieu d'un par application.

⏱️ Durée : environ 2 h · 💰 Coût : cluster EKS avec 3 nœuds `t3.small` + 1 Network Load Balancer (environ 0,30 à 0,40 $/heure). Pense au [nettoyage](#-nettoyage).

## ✅ Prérequis

- Le jour 55 terminé : ArgoCD installé par Terraform, et les applications `django-dev` et `django-prod` **Synced** et **Healthy**
- **Un nom de domaine** dont tu gères les enregistrements DNS (ici `nupxia.com`, chez Namecheap)
- Les trois dépôts du projet :

| Dépôt | Rôle aujourd'hui |
|---|---|
| 🏗️ [`django-production-grade-infrastructure-aws`](https://github.com/ndongchrist/django-production-grade-infrastructure-aws) | Installe **Envoy Gateway** et **cert-manager** (Terraform) |
| 📦 [`django-production-grade-gitops-aws`](https://github.com/ndongchrist/django-production-grade-gitops-aws) | Décrit la **Gateway**, les **certificats** et les **routes** (ArgoCD les applique) |
| 🐍 [`django-production-grade-app-aws`](https://github.com/ndongchrist/django-production-grade-app-aws) | Aucun changement aujourd'hui |

---

## 1. Pourquoi pas Ingress NGINX ?

Pendant des années, pour publier une application Kubernetes sur Internet, on utilisait une ressource **Ingress**
avec le contrôleur **Ingress NGINX**. Tu le verras encore dans beaucoup de tutoriels.

**Mais Ingress NGINX a été mis à la retraite en mars 2026** par la communauté Kubernetes : plus aucune mise à jour,
plus aucun correctif de sécurité. L'utiliser aujourd'hui sur un site exposé à Internet est un risque.

La communauté recommande de passer à la **Gateway API**, le successeur officiel d'Ingress.
C'est ce qu'on apprend aujourd'hui, avec **Envoy Gateway** comme implémentation.

> 💡 Si tu tombes sur un tutoriel avec `kind: Ingress` et `ingressClassName: nginx`, tu sais maintenant
> que c'est l'ancienne méthode.

## 2. Comprendre en 5 minutes : l'accueil d'un immeuble de bureaux

Imagine un immeuble avec plusieurs entreprises à l'intérieur.

| Dans l'immeuble | Dans Kubernetes | Qui le gère ? |
|---|---|---|
| La société de gardiennage choisie pour l'accueil | **GatewayClass** : le logiciel qui fait le travail (Envoy) | La plateforme |
| La **porte d'entrée** unique de l'immeuble | **Gateway** : un seul load balancer AWS pour tout le monde | La plateforme |
| Les **guichets** de l'accueil, un par entreprise | **Listeners** (écouteurs) : un par nom de domaine | La plateforme |
| Le **panneau** « Société Dev → 3e étage, bureau 12 » | **HTTPRoute** : « ce nom de domaine → ce Service » | Chaque application |
| Le service qui fait renouveler les **cartes d'identité** des entreprises à la préfecture | **cert-manager**, qui demande les certificats à **Let's Encrypt** | La plateforme |

L'idée importante : **la plateforme gère la porte et les guichets, chaque application pose son propre panneau.**
Une équipe peut publier son application sans toucher à la Gateway.

### Ce qu'on construit

```
                     🌍 Internet
                         │
          devops60.nupxia.com, dev.…, argocd.…   (DNS Namecheap → CNAME)
                         │
                ┌────────▼────────┐
                │  AWS Network     │   UN SEUL load balancer
                │  Load Balancer   │
                └────────┬────────┘
                ┌────────▼────────────────────────────────┐
                │  Gateway "main"  (proxy Envoy)          │
                │   :80   http        → redirection HTTPS │
                │   :443  https-prod  🔒 prod-tls         │
                │   :443  https-dev   🔒 dev-tls          │
                │   :443  https-argocd🔒 argocd-tls       │
                └───┬──────────────┬──────────────┬───────┘
          HTTPRoute │    HTTPRoute │    HTTPRoute │
          ┌─────────▼───┐ ┌────────▼────┐ ┌───────▼──────┐
          │ django-prod │ │ django-dev  │ │ argocd-server│
          │ (3 pods)    │ │ (1 pod)     │ │              │
          └─────────────┘ └─────────────┘ └──────────────┘

     cert-manager ⇄ Let's Encrypt : obtient et renouvelle les 3 certificats
```

### Comment Let's Encrypt vérifie que le domaine est à nous (le défi HTTP-01)

1. cert-manager demande un certificat pour `dev.devops60.nupxia.com`
2. Let's Encrypt répond : « Prouve que ce domaine est à toi : publie ce jeton secret sur
   `http://dev.devops60.nupxia.com/.well-known/acme-challenge/<jeton>` »
3. cert-manager crée une **HTTPRoute temporaire** sur l'écouteur `http` de la Gateway, qui sert ce jeton
4. Let's Encrypt appelle l'adresse, trouve le jeton → **certificat délivré** (valable 90 jours)
5. cert-manager supprime la route temporaire, range le certificat dans un Secret, et le **renouvellera tout seul**
   environ 30 jours avant son expiration

> ⚠️ Conséquence : **le DNS doit pointer vers notre load balancer** pour que le certificat soit délivré.
> Tant que ce n'est pas le cas, le défi reste en attente. C'est normal.

---

## 3. Qui gère quoi ?

| Brique | Où | Appliqué par |
|---|---|---|
| **Envoy Gateway** (le contrôleur) et les CRDs de la Gateway API | `infra/gateway.tf` (dépôt infrastructure) | Terraform |
| **cert-manager** | `infra/gateway.tf` (dépôt infrastructure) | Terraform |
| GatewayClass, EnvoyProxy, Gateway, émetteurs de certificats, redirection HTTPS, route d'ArgoCD | `platform/` (ce dépôt) | ArgoCD, application `platform` |
| La route de chaque application (HTTPRoute) | `charts/django-app/templates/httproute.yaml` (ce dépôt) | ArgoCD, applications `django-dev` et `django-prod` |

> 💡 **Pourquoi deux outils ?** Terraform installe les **logiciels** de la plateforme (et leurs CRDs).
> ArgoCD applique leur **configuration** : c'est du YAML qui évolue souvent, relu en pull request, comme le reste.

---

## ⚠️ Avant de commencer : deux remplacements obligatoires

**1. Ton adresse e-mail**, dans `platform/cluster-issuers.yaml` (deux fois) : remplace `ton-email@example.com`.
Let's Encrypt **refuse** les adresses en `example.com`, et utilise ton adresse pour t'alerter si un certificat va expirer.

**2. Ton nom de domaine**, si tu n'utilises pas `devops60.nupxia.com` :

```bash
grep -rl "devops60.nupxia.com" platform environments \
  | xargs sed -i 's/devops60\.nupxia\.com/devops60.ton-domaine.com/g'
```

---

## Étape 1 — Installer Envoy Gateway et cert-manager (Terraform) 🏗️

*Dans le dépôt `django-production-grade-infrastructure-aws`.*

| Fichier | Changement |
|---|---|
| `infra/gateway.tf` | 🆕 Deux `helm_release` : **Envoy Gateway** (v1.9.4, avec la Gateway API v1.6.1) et **cert-manager** (v1.21.3) |
| `infra/envoy-gateway-values.yaml` | 🆕 Réglages du contrôleur Envoy Gateway |
| `infra/cert-manager-values.yaml` | 🆕 Réglages de cert-manager, avec l'option **indispensable** `gatewayAPI.enabled: true` |
| `infra/argocd-values.yaml` | `server.insecure: true` : le HTTPS d'ArgoCD est maintenant géré par la Gateway |
| `infra/variables.tf` | **3 nœuds** au lieu de 2, et les versions des deux nouveaux charts |
| `infra/outputs.tf` | La commande pour lire l'adresse du load balancer, et le nouvel accès de secours à ArgoCD |

Trois points à comprendre :

**`gatewayAPI.enabled: true`** dans `cert-manager-values.yaml`. Sans cette option, cert-manager ignore
complètement les Gateways, et aucun certificat n'est jamais demandé. ⚠️ Beaucoup de tutoriels utilisent
l'ancien nom `enableGatewayAPI`, aujourd'hui déprécié.

**`depends_on = [helm_release.envoy_gateway]`** sur cert-manager : cert-manager doit démarrer **après**
l'installation des CRDs de la Gateway API, sinon il ne les voit pas.

**Pourquoi 3 nœuds ?** Sur AWS, un `t3.small` accepte **au maximum 11 pods** (une limite liée à ses cartes réseau).
Avec les pods système, ArgoCD, Envoy Gateway, cert-manager et nos applications, deux nœuds ne suffisent plus.

```bash
cd infra
terraform init -upgrade
terraform plan    # 2 helm_release à créer, ArgoCD et le groupe de nœuds à modifier
terraform apply
```

Vérifie :

```bash
kubectl get nodes                          # 3 nœuds Ready
kubectl get pods -n envoy-gateway-system   # envoy-gateway Running
kubectl get pods -n cert-manager           # 3 pods Running : cert-manager, cainjector, webhook
kubectl get crd | grep gateway.networking  # les CRDs de la Gateway API sont installées
```

---

## Étape 2 — La configuration de la plateforme (`platform/`) 📦

*Dans ce dépôt.* Six fichiers, appliqués par une nouvelle application ArgoCD, `argocd/apps/platform.yaml`.

| Fichier | Rôle |
|---|---|
| `envoyproxy.yaml` | Réglages du proxy Envoy : demander à AWS un **Network Load Balancer** (NLB) |
| `gatewayclass.yaml` | « Nos Gateways sont gérées par Envoy Gateway, avec les réglages de `envoyproxy.yaml` » |
| `gateway.yaml` | **La porte d'entrée** : un écouteur HTTP (port 80) et trois écouteurs HTTPS (port 443), un par adresse |
| `cluster-issuers.yaml` | Deux émetteurs de certificats : `letsencrypt-staging` (test) et `letsencrypt` (production) |
| `http-to-https.yaml` | Redirige tout le trafic HTTP vers HTTPS |
| `argocd-route.yaml` | Publie l'interface d'ArgoCD sur `argocd.devops60.nupxia.com` |

### Zoom sur `gateway.yaml`

```yaml
metadata:
  annotations:
    cert-manager.io/cluster-issuer: letsencrypt   # 👈 la seule ligne pour avoir des certificats
spec:
  gatewayClassName: envoy
  listeners:
    - name: http                  # port 80
      protocol: HTTP
      port: 80
    - name: https-dev             # port 443, pour UNE adresse
      protocol: HTTPS
      port: 443
      hostname: dev.devops60.nupxia.com
      tls:
        certificateRefs:
          - name: dev-tls         # 👈 cert-manager range le certificat ici
      allowedRoutes:
        namespaces:
          from: All               # les routes de tous les namespaces peuvent s'y accrocher
```

L'annotation `cert-manager.io/cluster-issuer` suffit : cert-manager lit **chaque écouteur HTTPS** et crée
automatiquement un certificat pour son `hostname`, rangé dans le Secret de `certificateRefs`. Rien d'autre à écrire.

### Zoom sur `http-to-https.yaml`

Une route accrochée à l'écouteur `http`, sans nom de domaine, qui renvoie tout le monde vers `https://` avec un code **301**.

> 🧠 **Et les défis Let's Encrypt ?** Ils passent aussi par le port 80. Ils ne sont pas redirigés, car la route temporaire
> de cert-manager vise un chemin **exact** (`/.well-known/acme-challenge/<jeton>`) : dans la Gateway API,
> la règle la plus précise est toujours prioritaire.

### Zoom sur `cluster-issuers.yaml` : staging ou production ?

| Émetteur | Certificat | Limite |
|---|---|---|
| `letsencrypt-staging` | De **test** : le navigateur affiche un avertissement | Très large : idéal pour les essais |
| `letsencrypt` | **Vrai** certificat, reconnu partout 🔒 | **5 certificats identiques par semaine** pour un même nom de domaine |

La Gateway utilise `letsencrypt`. Si tu fais beaucoup d'essais (cluster recréé plusieurs fois par semaine),
passe temporairement l'annotation de la Gateway à `letsencrypt-staging` pour ne pas atteindre la limite.

---

## Étape 3 — Chaque application publie sa propre route 🧭

*Dans ce dépôt, le chart `charts/django-app` (version 0.3.0).*

**Nouveau template : `templates/httproute.yaml`.** C'est le « panneau » de l'application :

```yaml
kind: HTTPRoute
spec:
  parentRefs:
    - name: main                 # la Gateway
      namespace: gateway
      sectionName: https-dev     # l'écouteur (le guichet)
  hostnames:
    - "dev.devops60.nupxia.com"
  rules:
    - backendRefs:
        - name: django-app       # notre Service
          port: 80
```

**Les réglages, dans `environments/dev/values.yaml` (et pareil pour la prod) :**

```yaml
httpRoute:
  enabled: true
  hostname: dev.devops60.nupxia.com
  gateway:
    sectionName: https-dev
```

**Et le `service.type: LoadBalancer` a disparu des deux environnements.** Le Service redevient `ClusterIP` :
il n'est plus joignable directement depuis Internet, seulement à travers la Gateway.
Conséquence : quand ArgoCD appliquera ce changement, **AWS supprimera les deux anciens load balancers** du jour 55. Économie !

> 💡 Le garde-fou `required` du jour 54 protège aussi la route : si `hostname` ou `sectionName` manque,
> le chart refuse de produire le YAML, et le check « Valider la configuration » échoue avant d'atteindre le cluster.

Vérifie en local :

```bash
helm template django-app charts/django-app -f environments/prod/values.yaml | grep -A15 "kind: HTTPRoute"
```

---

## Étape 4 — Pousser, et laisser ArgoCD travailler 🚀

```bash
git add .
git commit -m "Jour 56 : Gateway API, cert-manager et HTTPS"
git push
```

> 💡 On peut pousser directement sur `main` ici, car ce changement ne touche pas au tag de l'image.
> En équipe, ce serait une pull request relue, comme pour une promotion.

Ouvre ArgoCD (dernière fois avec `port-forward` : à l'étape 7, il aura sa propre adresse HTTPS) :

```bash
kubectl -n argocd port-forward svc/argocd-server 8080:80
# puis http://localhost:8080
```

> ⚠️ Depuis `server.insecure: true`, ArgoCD répond en **HTTP** dans le cluster : on vise le port **80**
> et on ouvre **http**://localhost:8080 (et non plus https et 443).

Dans la minute :
1. La nouvelle application **`platform`** apparaît (créée par `root`, grâce au pattern App of Apps)
2. `platform` crée la GatewayClass, la Gateway, les émetteurs de certificats et les routes
3. `django-dev` et `django-prod` se mettent à jour : Service en `ClusterIP`, nouvelle HTTPRoute

Vérifie la Gateway :

```bash
kubectl get gateway -n gateway
```

```
NAME   CLASS   ADDRESS                                                PROGRAMMED   AGE
main   envoy   a1b2c3d4e5f6...-1234567890.elb.eu-west-3.amazonaws.com   True         2m
```

`PROGRAMMED: True` et une `ADDRESS` : notre load balancer existe. Le NLB peut mettre **2 à 3 minutes** à être prêt.

---

## Étape 5 — Faire pointer le domaine vers le load balancer (Namecheap) 🌐

Récupère l'adresse du load balancer :

```bash
kubectl get gateway main -n gateway -o jsonpath='{.status.addresses[0].value}'; echo
```

Dans Namecheap : **Domain List** → `nupxia.com` → **Manage** → onglet **Advanced DNS** → **Add New Record**.
Ajoute **trois** enregistrements de type **CNAME** :

| Type | Host | Value | TTL |
|---|---|---|---|
| CNAME Record | `devops60` | l'adresse du load balancer | 5 min |
| CNAME Record | `dev.devops60` | l'adresse du load balancer | 5 min |
| CNAME Record | `argocd.devops60` | l'adresse du load balancer | 5 min |

> 💡 **Pourquoi CNAME et pas A ?** Un load balancer AWS n'a pas d'adresse IP fixe : AWS la change quand il veut.
> Un CNAME dit « ce nom = cet autre nom », et c'est AWS qui garde son nom à jour.
>
> 💡 Dans Namecheap, le champ **Host** contient seulement la partie **avant** `nupxia.com`.

Vérifie (après quelques minutes) :

```bash
nslookup dev.devops60.nupxia.com
```

La réponse doit mentionner l'adresse `...elb.eu-west-3.amazonaws.com`.

> ⚠️ **À chaque recréation du cluster**, AWS crée un **nouveau** load balancer, avec une nouvelle adresse :
> il faudra mettre à jour ces trois enregistrements. (En entreprise, l'outil **ExternalDNS** le fait automatiquement,
> avec Route 53.)

---

## Étape 6 — Regarder cert-manager obtenir les certificats 🔒

```bash
kubectl get certificate -n gateway
```

Au début :

```
NAME         READY   SECRET       AGE
argocd-tls   False   argocd-tls   3m
dev-tls      False   dev-tls      3m
prod-tls     False   prod-tls     3m
```

Puis, une fois le DNS propagé (quelques minutes) :

```
NAME         READY   SECRET       AGE
argocd-tls   True    argocd-tls   6m
dev-tls      True    dev-tls      6m
prod-tls     True    prod-tls     6m
```

Pour voir **où en est** un certificat, suis la chaîne cert-manager :

```bash
kubectl describe certificate dev-tls -n gateway   # le certificat
kubectl get certificaterequest,order,challenge -n gateway
kubectl describe challenge -n gateway             # le défi en cours (et pourquoi il attend)
```

> 🧠 **La chaîne cert-manager** : `Certificate` (ce qu'on veut) → `CertificateRequest` (la demande) →
> `Order` (la commande chez Let's Encrypt) → `Challenge` (le défi HTTP-01). Quand ça bloque, c'est presque toujours
> au niveau du **Challenge**, et son `describe` dit pourquoi.

Un message comme `Waiting for HTTP-01 challenge propagation: ... no such host` ou `... connection refused`
veut juste dire que le DNS n'est **pas encore** propagé : cert-manager vérifie lui-même que le jeton est joignable
**avant** de demander la validation à Let's Encrypt, et réessaie tout seul. Patiente.

---

## Étape 7 — Le moment de vérité ✅

Ouvre dans le navigateur :

- **https://devops60.nupxia.com** → la page affiche **PROD**, avec le cadenas 🔒
- **https://dev.devops60.nupxia.com** → la page affiche **DEV**, avec le cadenas 🔒
- **https://argocd.devops60.nupxia.com** → l'interface d'ArgoCD 🔒 (identifiant `admin`, même mot de passe qu'au jour 55)

Clique sur le cadenas → **Le certificat** : il est délivré par **Let's Encrypt**, valable 90 jours.

En ligne de commande :

```bash
# La redirection HTTP → HTTPS
curl -I http://devops60.nupxia.com
# HTTP/1.1 301 Moved Permanently
# location: https://devops60.nupxia.com/

# Le certificat
curl -vI https://dev.devops60.nupxia.com 2>&1 | grep -E "subject:|issuer:|expire"
```

Et vérifie que les anciens load balancers ont disparu :

```bash
kubectl get svc -A | grep LoadBalancer   # il n'en reste qu'UN : celui d'Envoy
```

---

## 🎬 Démo 1 — Une nouvelle version, une adresse qui ne change plus

Pousse une modification dans le dépôt de l'application, comme au jour 55. La dev se met à jour, puis la prod
après fusion de la pull request de promotion. Cette fois, tu n'as **plus besoin de chercher l'adresse** :
c'est toujours `https://dev.devops60.nupxia.com` et `https://devops60.nupxia.com`.

## 🔁 Démo 2 — Le renouvellement automatique

```bash
kubectl describe certificate prod-tls -n gateway | grep -E "Not After|Renewal Time"
```

`Renewal Time` est environ **30 jours avant** `Not After` (l'expiration). Ce jour-là, cert-manager renouvellera
le certificat tout seul, sans coupure. Plus personne n'oublie de renouveler un certificat.

## 🛡️ Démo 3 — Le self-heal fonctionne aussi pour la plateforme

```bash
kubectl delete httproute http-to-https -n gateway
curl -I http://devops60.nupxia.com    # plus de redirection…
```

Attends quelques secondes : ArgoCD recrée la route (`selfHeal: true` sur l'application `platform`), et la
redirection revient. La configuration réseau est protégée par Git, comme le reste.

---

## 🛠️ Erreurs fréquentes

| Symptôme | Cause | Solution |
|---|---|---|
| Certificat `READY False`, challenge `no such host` | Le DNS ne pointe pas (encore) vers le load balancer | Vérifie les 3 CNAME dans Namecheap, puis `nslookup` ; patiente quelques minutes |
| Challenge `connection refused` ou `timeout` | Le NLB n'est pas encore prêt, ou l'écouteur `http` manque | Patiente 2 à 3 min ; vérifie `kubectl get gateway -n gateway` |
| Aucun `Certificate` créé dans `gateway` | cert-manager ne surveille pas les Gateways | Vérifie `gatewayAPI.enabled: true` dans `cert-manager-values.yaml`, puis `kubectl rollout restart deploy/cert-manager -n cert-manager` |
| ClusterIssuer `READY False`, erreur `contact email has forbidden domain` | L'e-mail `example.com` n'a pas été remplacé | Corrige `platform/cluster-issuers.yaml` et pousse |
| `too many certificates already issued` | Limite de Let's Encrypt (5 certificats identiques par semaine) | Passe la Gateway sur `letsencrypt-staging`, ou attends quelques jours |
| Gateway `PROGRAMMED: False` ou sans adresse | Envoy Gateway pas prêt, ou mauvais nom de GatewayClass | `kubectl describe gateway main -n gateway` ; vérifie `kubectl get gatewayclass` (`ACCEPTED: True`) |
| HTTPRoute non acceptée (`NotAllowedByListeners`) | Mauvais `sectionName`, ou `hostname` différent de celui de l'écouteur | `kubectl describe httproute -n django-dev` ; compare avec `gateway.yaml` |
| La page affiche `no healthy upstream` | La route pointe vers un Service sans pod prêt | `kubectl get pods -n django-dev` |
| ArgoCD : boucle de redirections (`ERR_TOO_MANY_REDIRECTS`) | ArgoCD tente aussi de rediriger vers HTTPS | Vérifie `server.insecure: true` dans `argocd-values.yaml`, puis `terraform apply` |
| Pods en `Pending` (`Too many pods`) | Limite de 11 pods par `t3.small` | `node_desired_size = 3` (étape 1) |
| `terraform destroy` bloqué sur le VPC | Le NLB de la Gateway existe encore | Voir [nettoyage](#-nettoyage) : supprimer `root` d'abord |

## 📝 Exercices

1. **Une nouvelle adresse** : publie la dev aussi sur `test.devops60.nupxia.com`. Que faut-il ajouter dans `gateway.yaml` ?
   Et dans Namecheap ? Combien de temps avant que le certificat soit prêt ?
2. **Staging** : passe l'annotation de la Gateway à `letsencrypt-staging`, supprime le Secret `dev-tls`, et observe
   l'avertissement du navigateur. Pourquoi les certificats de staging ne sont-ils pas reconnus ? Reviens ensuite à `letsencrypt`.
3. **Qui a le droit de s'accrocher ?** Les écouteurs HTTPS acceptent les routes de **tous** les namespaces (`from: All`).
   Remplace par `from: Selector` avec un label, et ajoute ce label aux namespaces `django-dev` et `django-prod`.
   Indice : `managedNamespaceMetadata` dans les applications ArgoCD.
4. **Lecture** : dans le navigateur, quel est le nom de domaine indiqué dans le certificat de `argocd.devops60.nupxia.com` ?
   Pourquoi n'est-ce pas le même que celui de la prod ?

---

## 🧹 Nettoyage

Le load balancer de la Gateway a été créé par **Envoy Gateway**, à partir d'une Gateway gérée par **ArgoCD**.
Comme au jour 55, on supprime d'abord ce qu'ArgoCD a créé :

```bash
# 1. Dans ce dépôt : supprime root → platform, django-dev, django-prod → la Gateway → le NLB
kubectl delete -f argocd/root.yaml
kubectl get applications -n argocd   # attends qu'il n'y en ait plus
kubectl get svc -A | grep LoadBalancer   # plus aucun load balancer

# 2. Dans le dépôt infrastructure
cd infra && terraform destroy
```

**Quand tu recrées le cluster** :

```bash
terraform apply                       # cluster + ArgoCD + Envoy Gateway + cert-manager
kubectl apply -f argocd/root.yaml     # ArgoCD recrée TOUT depuis Git
```

Puis **mets à jour les 3 CNAME** dans Namecheap avec la nouvelle adresse du load balancer.
Les certificats sont redemandés automatiquement (attention à la limite de 5 par semaine).

## 🔜 Prochaine étape

Nos applications sont en ligne, en HTTPS, avec de vraies adresses. Mais comment savoir si elles vont bien,
combien de requêtes elles reçoivent, et être prévenu en cas de panne ?
Demain : **le monitoring de production avec Prometheus, Grafana et des alertes sur Telegram**.
