# django-production-grade-gitops-aws

**Ce qui tourne dans le cluster** pour le projet *DevOps 60 jours* : ArgoCD lit ce dépôt et aligne le cluster EKS sur son contenu.

## Les trois dépôts du projet

| Dépôt | Contenu |
|---|---|
| 🏗️ [`django-production-grade-infrastructure-aws`](https://github.com/ndongchrist/django-production-grade-infrastructure-aws) | Terraform : réseau, cluster EKS, ECR, ArgoCD, Envoy Gateway, cert-manager |
| 🐍 [`django-production-grade-app-aws`](https://github.com/ndongchrist/django-production-grade-app-aws) | Le code Django, le Dockerfile, le pipeline CI |
| 📦 **`django-production-grade-gitops-aws`** (ce dépôt) | Le chart Helm, les réglages dev et prod, la configuration de la plateforme, les applications ArgoCD |

## Contenu

```
├── argocd/
│   ├── root.yaml          # l'application racine : appliquée UNE fois avec kubectl
│   └── apps/              # project, django-dev, django-prod, platform
├── charts/django-app/     # le chart Helm de l'application
├── environments/
│   ├── dev/values.yaml    # le tag est mis à jour automatiquement par le pipeline
│   └── prod/values.yaml   # le tag est mis à jour par pull request de promotion
├── platform/              # Gateway, certificats Let's Encrypt, redirection HTTPS, route d'ArgoCD
└── docs/                  # les guides du cours
```

## Adresses

| Adresse | Application |
|---|---|
| https://devops60.nupxia.com | Production |
| https://dev.devops60.nupxia.com | Développement |
| https://argocd.devops60.nupxia.com | ArgoCD |

## Les guides du cours

| Jour | Sujet | Guide |
|---|---|---|
| 55 | GitOps avec ArgoCD | [docs/jour-55.md](docs/jour-55.md) |
| 56 | Nom de domaine et HTTPS : Gateway API, Envoy Gateway, cert-manager | [docs/jour-56.md](docs/jour-56.md) |

## Démarrage rapide (cluster neuf)

```bash
# 1. Dans le dépôt infrastructure
cd infra && terraform apply

# 2. Dans ce dépôt : brancher ArgoCD sur Git (une seule fois)
kubectl apply -f argocd/root.yaml

# 3. Mettre à jour les 3 CNAME DNS avec l'adresse du load balancer
kubectl get gateway main -n gateway -o jsonpath='{.status.addresses[0].value}'; echo
```
