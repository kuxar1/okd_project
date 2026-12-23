Для виконання завдання вам потрібний акаунт AWS та доменне ім'я.  
1. Зареєструвати або використати існуючий AWS акаунт (краще реєструвати новий щоб були кредити на ресурси)  
2. Зареєструвати або використати існуюче доменне ім'я (можна зареєструвати безкоштовно в зоні pp.ua)  
3. Розгорнути у вашому акаунті AWS кластер OKD. Версія релізу - 4.12.0-0.okd-2023-04-16-041331  
4. Замінити на кластері самопідписні сертифікати.  
5. Надати URL кластера та пароль від користувача kubeadmin для перевірки завдання.

# Виконання завдання
## Важлива інформація про рішення які були прийняті під час виконання завдання:
1. В завданні використовується існуючий AWS акаунт без кредитів на ресурси, тому було прийнято рішення створювати не повноцінний кластер OKD, а лише control plane вузол в одній зоні доступності для економії;
2. В завданні використовується уже наявне доменне ім'я `devopsing.dev`, що зареєстроване і хоститься в Claudflare, тому в завданні використовується делегування DNS, що дозволяє перенаправити запити `okd.devopsing.dev` з Claudflare в зону AWS Route 53;
3. Виконання завдання складається з трьох частин:
    - створення базової інфраструктури за допомогою Terraform;
    - підготовка файлів конфігурації і TLS сертифікатів для кластера;
    - безпосереднє створення кластера;
4. За допомогою Terraform створюються наступні ресурси:
    - окремий користувач `okd-installer` зі своїми ключами доступу і правами адміністратора для створення кластера;
    - S3 bucket в який завантажується локальний образ Fedora CoreOS і створює з нього AMI образ для розгортання кластеру. Це потрібно через те, що Fedora зберігає образи лише за останні 24 місяці, а версія релізу 4.12.0-0.okd-2023-04-16-041331 старіше;
    - DNS запис `okd.devopsing.dev`, що використовується в кластер;
5. Terraform state зберігається в S3 bucket, що описаний і керується окремим проектом. 

## Схема проекту:
  
```mermaid
flowchart LR
  user(["Користувач"])
  subgraph dns ["DNS"]
    cf["Cloudflare: devopsing.dev"] -->|"NS okd"| r53["Route 53: okd.devopsing.dev"]
  end
  subgraph vpc ["VPC, одна зона доступності"]
    nlb["NLB"] --> node["Вузол OKD: control plane + worker"]
    clb["Classic LB"] --> node
    node --> nat["NAT gateway"]
  end
  user --> dns
  user -->|"api, порт 6443"| nlb
  user -->|"консоль і застосунки, порт 443"| clb
  nat --> quay["quay.io"]
```
## Структура локальних файлів проекту
```
├── README.md
├── bin
│   ├── oc
│   └── openshift-install
├── build
│   ├── fcos.vmdk
├── install-config-template.yaml
├── manifests
│   └── certificates.yaml
└── terraform
    ├── ami.tf
    ├── backend.tf
    ├── dns.tf
    ├── installer_user.tf
    ├── outputs.tf
    ├── providers.tf
    ├── variables.tf
    └── versions.tf
```
## Етапи створення кластеру
### 1. Створення ресурсів описаних в Terraform
**Виконуємо init, plan, apply:**
```bash
terraform -chdir=terraform init
```
```bash
terraform -chdir=terraform plan
```
```bash
terraform -chdir=terraform apply
```
**В результаті отримуємо:**

| Файл                | Ресурси                                       | Ціль                                            |
| ------------------- | --------------------------------------------- | ----------------------------------------------- |
| `dns.tf`            | зона Route 53 `okd.devopsing.dev`             | установщик і сам кластер створюють в ній записи |
| `ami.tf`            | S3 bucker, роль `okd-vmimport`, снапшот, AMI  | шлях образу: файл → S3 → снапшот → AMI          |
| `installer_user.tf` | користувач `okd-installer`, його права і ключ | від його імені працює установщик                |

**Отримуємо список NS серверів зони в Rouse 53 і добавляємо в Cloudflare DNS для домена `devopsing.dev` ім'я `okd` з чотирма записами типу `NS`:**
```bash
terraform -chdir=terraform output cloudflare_ns_records
```
**Результат:**
```
tolist([
  "ns-1040.awsdns-02.org",
  "ns-1689.awsdns-19.co.uk",
  "ns-324.awsdns-40.com",
  "ns-880.awsdns-46.net",
])
```
**Перевірка після додавання:**
```bash
dig +short NS okd.devopsing.dev @1.1.1.1
```
**Результат:**
```
ns-1040.awsdns-02.org.
ns-1689.awsdns-19.co.uk.
ns-324.awsdns-40.com.
ns-880.awsdns-46.net.
```
### 2. Генерація TLS сертифікатів і підготовка файлу конфігурації для установщика
**Імпортуємо змінні середовища, які будут використовуватися в подальших командах:**
```bash
export PATH="$PWD/bin:$PATH"
outputs=$(terraform -chdir=terraform output -json)
export AWS_ACCESS_KEY_ID=$(jq -r .aws_access_key_id.value <<<"$outputs")
export AWS_SECRET_ACCESS_KEY=$(jq -r .aws_secret_access_key.value <<<"$outputs")
export REGION=$(jq -r .region.value <<<"$outputs")
export AWS_DEFAULT_REGION=$REGION
export AMI_ID=$(jq -r .ami_id.value <<<"$outputs")
export BASE_DOMAIN=$(jq -r .base_domain.value <<<"$outputs")
unset outputs AWS_PROFILE AWS_SESSION_TOKEN
export CLUSTER_NAME=dev
export CLUSTER_DOMAIN=$CLUSTER_NAME.$BASE_DOMAIN
export SSH_KEY=$(cut -d' ' -f1,2 ~/.ssh/okd.pub)
export KUBECONFIG=$PWD/cluster/auth/kubeconfig
```
**Перевіряємо, що далі ми працюємо від імені користувача `okd-installer`:**
```bash
aws sts get-caller-identity --query Arn --output text
```
**Генеруємо сертифікати:**
```bash
mkdir -p certs
```
```bash
docker run --rm --user "$(id -u):$(id -g)" --volume "$PWD/certs:/certs" \
  --env AWS_ACCESS_KEY_ID --env AWS_SECRET_ACCESS_KEY \
  certbot/dns-route53:v5.12.1 certonly --dns-route53 --non-interactive --agree-tos \
  --register-unsafely-without-email --keep-until-expiring \
  --config-dir /certs --work-dir /certs/work --logs-dir /certs/logs \
  --cert-name "$CLUSTER_DOMAIN" --domain "api.$CLUSTER_DOMAIN" --domain "*.apps.$CLUSTER_DOMAIN"
```
**Результат:**
```
Status: Downloaded newer image for certbot/dns-route53:v5.12.1
Saving debug log to /certs/logs/letsencrypt.log
Account registered.
Requesting a certificate for api.dev.okd.devopsing.dev and *.apps.dev.okd.devopsing.dev

Successfully received certificate.
Certificate is saved at: /certs/live/dev.okd.devopsing.dev/fullchain.pem
Key is saved at:         /certs/live/dev.okd.devopsing.dev/privkey.pem
This certificate expires on 2027-03-23.
These files will be updated when the certificate renews.
NEXT STEPS:
- The certificate will need to be renewed before it expires. Certbot can automatically renew the certificate in the background, but you may need to take steps to enable that functionality. See https://certbot.org/renewal-setup for instructions.

- - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

Help support the development of Certbot:
https://eff.org/support-certbot

- - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
```
**Додатково перевіряємо термін дії:**
```bash
openssl x509 -in "certs/live/$CLUSTER_DOMAIN/fullchain.pem" -noout -issuer -enddate -ext subjectAltName
```
```
issuer=C = US, O = Let's Encrypt, CN = YE1
notAfter=Mar 23 10:14:10 2027 GMT
X509v3 Subject Alternative Name:
    DNS:*.apps.dev.okd.devopsing.dev, DNS:api.dev.okd.devopsing.dev
```
Генеруємо файл конфігурації для установщика, шаблоном виступає файл install-config-template.yaml який має вигляд:
```yaml
apiVersion: v1
baseDomain: ${BASE_DOMAIN}
metadata:
  name: ${CLUSTER_NAME}

# One node is the control plane and the worker at the same time.
# 8 vCPU / 16 GB is the documented minimum for a single node.
controlPlane:
  name: master
  replicas: 1
  platform:
    aws:
      type: m6a.2xlarge
      zones: ["${REGION}a"]
      metadataService:
        authentication: Required
compute:
- name: worker
  replicas: 0
  platform:
    aws:
      zones: ["${REGION}a"]

platform:
  aws:
    region: ${REGION}
    amiID: ${AMI_ID}

capabilities:
  baselineCapabilitySet: None
  additionalEnabledCapabilities: [Console, Storage, CSISnapshot]

pullSecret: '{"auths":{"fake":{"auth":"aWQ6cGFzcwo="}}}'
sshKey: ${SSH_KEY}
```

| Поле                                              | Чому                                                                                             |
| ------------------------------------------------- | ------------------------------------------------------------------------------------------------ |
| `metadata.name`, `baseDomain`                     | разом дають домен кластера `dev.okd.devopsing.dev`                                               |
| `controlPlane.replicas: 1`, `compute.replicas: 0` | один вузол виступає в ролі control plane і воркера                                               |
| `zones` в обох групах                             | Одна зона доступності. Без цього установщик створив би NAT gateway в кожній зоні регіону         |
| `amiID`                                           | власний AMI завантажений за допомогою Terraform                                                  |
| `metadataService: Required`                       | тільки IMDSv2: підробним запитом (SSRF) не прочитати ключі вузла                                 |
| `capabilities`                                    | немає OperatorHub, samples, Insights і bare metal. Включити їх можна пізніше, виключити не можна |
| `pullSecret`                                      | OKD не потрібний аккаунт Red Hat, але поле обов'язкове                                           |
| `sshKey`                                          | вхід на вузли по SSH                                                                             |

Генеруємо файл конфігурації за допомогою `envsubst` і провіряємо результат:
```bash
mkdir -p cluster
```
```bash
envsubst < install-config-template.yaml > cluster/install-config.yaml
```
```bash
cat cluster/install-config.yaml
```
```yaml
apiVersion: v1
baseDomain: okd.devopsing.dev
metadata:
  name: dev

# One node is the control plane and the worker at the same time.
# 8 vCPU / 16 GB is the documented minimum for a single node.
controlPlane:
  name: master
  replicas: 1
  platform:
    aws:
      type: m6a.2xlarge
      zones: ["eu-central-1a"]
      metadataService:
        authentication: Required
compute:
- name: worker
  replicas: 0
  platform:
    aws:
      zones: ["eu-central-1a"]

platform:
  aws:
    region: eu-central-1
    amiID: ami-0866eab64712ce115

capabilities:
  baselineCapabilitySet: None
  additionalEnabledCapabilities: [Console, Storage, CSISnapshot]

pullSecret: '{"auths":{"fake":{"auth":"aWQ6cGFzcwo="}}}'
sshKey: ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBEDNzHtltMyY6jxXt+Tkk/5RcuQrCmHHqceMYTvg5fbOzKvOtq97O0q1p2EmVvDkRAv3kjBL0YDCAW4JVSdt9mo=
```
**Переконуємося, що версія установщика, така сама як в завданні:**
```bash
bin/openshift-install version
```
```
bin/openshift-install 4.12.0-0.okd-2023-04-16-041331
built from commit 4e5513ad5a5887a8036ba74ca48b1fa4eafe76cc
release image quay.io/openshift/okd@sha256:2b3d90157565bb1e227c1cd182154b498c4cf76360d8a57cc5d6d5a4a63794cb
release architecture amd64
```
**Генеруємо маніфести:**
```bash
openshift-install create manifests --dir cluster
```
```
INFO Credentials loaded from default AWS environment variables
INFO Consuming Install Config from target directory
WARNING Making control-plane schedulable by setting MastersSchedulable to true for Scheduler cluster settings
INFO Manifests created in: cluster/manifests and cluster/openshift
```
**Генеруємо ignition - програма першого завантаження Fedora CoreOS:**
```bash
openshift-install create ignition-configs --dir cluster
```
```
INFO Consuming Openshift Manifests from target directory
INFO Consuming Common Manifests from target directory
INFO Consuming Worker Machines from target directory
INFO Consuming OpenShift Install (Manifests) from target directory
INFO Consuming Master Machines from target directory
INFO Ignition-Configs created in: cluster and cluster/auth
```
## Створення OKD кластера
**Створюємо кластер:**
```bash
openshift-install create cluster --dir cluster
```
Лог процесу:
```
tail -f cluster/.openshift_install.log
```
**Результат:**
```
INFO Consuming Worker Ignition Config from target directory
INFO Consuming Bootstrap Ignition Config from target directory
INFO Consuming Master Ignition Config from target directory
INFO Credentials loaded from default AWS environment variables
INFO Creating infrastructure resources...
INFO Waiting up to 20m0s (until 3:22PM) for the Kubernetes API at https://api.dev.okd.devopsing.dev:6443...
INFO API v1.25.0-2824+27e744f55d2e99-dirty up
INFO Waiting up to 30m0s (until 3:37PM) for bootstrapping to complete...
INFO Destroying the bootstrap resources...
INFO Waiting up to 40m0s (until 4:01PM) for the cluster at https://api.dev.okd.devopsing.dev:6443 to initialize...
INFO Checking to see if there is a route at openshift-console/console...
INFO Install complete!
INFO To access the cluster as the system:admin user when using 'oc', run 'export KUBECONFIG=.../cluster/auth/kubeconfig'
INFO Access the OpenShift web-console here: https://console-openshift-console.apps.dev.okd.devopsing.dev
INFO Login to the console with user: "kubeadmin", and password: "*****"
INFO Time elapsed: 39m21s
```
## Налаштування кластера
Починаємо тільки після повідомлення `Install complete!`, до цього часу установщик ще сам працює з кластером. Команди виконуємо в терміналі, де імпортовані змінні середовища. Якщо термінал новий, спочатку імпортуємо їх ще раз.
### 1. Перевірка стану кластера
**Перевіряємо версію кластера:**
```bash
oc get clusterversion
```
**Результат:**
```
NAME      VERSION                          AVAILABLE   PROGRESSING   SINCE   STATUS
version   4.12.0-0.okd-2023-04-16-041331   True        False         3m56s   Cluster version is 4.12.0-0.okd-2023-04-16-041331
```
**Перевіряємо, що вузол готовий і має ролі control plane і воркера:**
```bash
oc get nodes
```
**Результат:**
```
NAME                                           STATUS   ROLES                         AGE   VERSION
ip-10-0-254-94.eu-central-1.compute.internal   Ready    control-plane,master,worker   27m   v1.25.8+27e744f
```
**Перевіряємо оператори, для кожного має бути `AVAILABLE=True`, `PROGRESSING=False`, `DEGRADED=False`:**
```bash
oc get clusteroperators
```
**Результат:**
```
NAME                                       VERSION                          AVAILABLE   PROGRESSING   DEGRADED   SINCE   MESSAGE
authentication                             4.12.0-0.okd-2023-04-16-041331   True        False         False      9m14s
cloud-controller-manager                   4.12.0-0.okd-2023-04-16-041331   True        False         False      26m
cloud-credential                           4.12.0-0.okd-2023-04-16-041331   True        False         False      26m
cluster-autoscaler                         4.12.0-0.okd-2023-04-16-041331   True        False         False      24m
config-operator                            4.12.0-0.okd-2023-04-16-041331   True        False         False      24m
console                                    4.12.0-0.okd-2023-04-16-041331   True        False         False      10m
control-plane-machine-set                  4.12.0-0.okd-2023-04-16-041331   True        False         False      24m
csi-snapshot-controller                    4.12.0-0.okd-2023-04-16-041331   True        False         False      24m
dns                                        4.12.0-0.okd-2023-04-16-041331   True        False         False      23m
etcd                                       4.12.0-0.okd-2023-04-16-041331   True        False         False      20m
image-registry                             4.12.0-0.okd-2023-04-16-041331   True        False         False      12m
ingress                                    4.12.0-0.okd-2023-04-16-041331   True        False         False      16m
kube-apiserver                             4.12.0-0.okd-2023-04-16-041331   True        False         False      17m
kube-controller-manager                    4.12.0-0.okd-2023-04-16-041331   True        False         False      18m
kube-scheduler                             4.12.0-0.okd-2023-04-16-041331   True        False         False      17m
kube-storage-version-migrator              4.12.0-0.okd-2023-04-16-041331   True        False         False      24m
machine-api                                4.12.0-0.okd-2023-04-16-041331   True        False         False      20m
machine-approver                           4.12.0-0.okd-2023-04-16-041331   True        False         False      23m
machine-config                             4.12.0-0.okd-2023-04-16-041331   True        False         False      23m
monitoring                                 4.12.0-0.okd-2023-04-16-041331   True        False         False      7m55s
network                                    4.12.0-0.okd-2023-04-16-041331   True        False         False      26m
node-tuning                                4.12.0-0.okd-2023-04-16-041331   True        False         False      24m
openshift-apiserver                        4.12.0-0.okd-2023-04-16-041331   True        False         False      12m
openshift-controller-manager               4.12.0-0.okd-2023-04-16-041331   True        False         False      18m
operator-lifecycle-manager                 4.12.0-0.okd-2023-04-16-041331   True        False         False      24m
operator-lifecycle-manager-catalog         4.12.0-0.okd-2023-04-16-041331   True        False         False      24m
operator-lifecycle-manager-packageserver   4.12.0-0.okd-2023-04-16-041331   True        False         False      16m
service-ca                                 4.12.0-0.okd-2023-04-16-041331   True        False         False      24m
storage                                    4.12.0-0.okd-2023-04-16-041331   True        False         False      23m
```
### 2. Заміна самопідписних сертифікатів
**Перевіряємо, хто видав поточні сертифікати консолі і API:**
```bash
openssl s_client -connect "console-openshift-console.apps.$CLUSTER_DOMAIN:443" </dev/null 2>/dev/null | openssl x509 -noout -issuer -enddate -ext subjectAltName
```
```
issuer=CN = ingress-operator@1798038860
notAfter=Dec 22 15:14:21 2028 GMT
X509v3 Subject Alternative Name:
    DNS:*.apps.dev.okd.devopsing.dev
```
```bash
openssl s_client -connect "api.$CLUSTER_DOMAIN:6443" </dev/null 2>/dev/null | openssl x509 -noout -issuer -enddate -ext subjectAltName
```
```
issuer=OU = openshift, CN = kube-apiserver-lb-signer
notAfter=Jan 22 15:13:15 2027 GMT
X509v3 Subject Alternative Name:
    DNS:api.dev.okd.devopsing.dev
```
Обидва сертифікати видані внутрішніми CA кластера, яким браузер не довіряє. Пропустити попередження і відкрити консоль не вийде: домени `.dev` входять в список HSTS preload.
  
**Завантажуємо сертифікат Let's Encrypt в кластер. Секретів два, бо роутер читає сертифікат з namespace `openshift-ingress`, а API server з `openshift-config`:**
```bash
oc create secret tls letsencrypt -n openshift-ingress --cert="certs/live/$CLUSTER_DOMAIN/fullchain.pem" --key="certs/live/$CLUSTER_DOMAIN/privkey.pem"
```
```bash
oc create secret tls letsencrypt -n openshift-config --cert="certs/live/$CLUSTER_DOMAIN/fullchain.pem" --key="certs/live/$CLUSTER_DOMAIN/privkey.pem"
```
Вказуємо кластеру, де використовувати цей сертифікат, шаблоном виступає файл `manifests/certificates.yaml`, який має вигляд:
```yaml
apiVersion: operator.openshift.io/v1
kind: IngressController
metadata:
  name: default
  namespace: openshift-ingress-operator
spec:
  defaultCertificate:
    name: letsencrypt
---
apiVersion: config.openshift.io/v1
kind: APIServer
metadata:
  name: cluster
spec:
  servingCerts:
    namedCertificates:
    - names: ["api.${CLUSTER_DOMAIN}"]
      servingCertificate:
        name: letsencrypt
```
  
| Поле                 | Чому                                                                                                                          |
| -------------------- | ----------------------------------------------------------------------------------------------------------------------------- |
| `defaultCertificate` | сертифікат для консолі, сторінки входу і всіх інших адрес `*.apps`                                                            |
| `namedCertificates`  | сертифікат для API, вибирається за ім'ям, до якого звертається клієнт                                                         |
| `names`              | тільки публічне ім'я `api`. Внутрішнє `api-int` не змінюємо: через нього працює сам вузол, а він довіряє лише внутрішньому CA |
  
**Підставляємо домен за допомогою `envsubst` і застосовуємо:**
```bash
envsubst < manifests/certificates.yaml | oc apply --server-side --force-conflicts -f -
```
**Очікуваний результат:**
```
ingresscontroller.operator.openshift.io/default serverside-applied
apiserver.config.openshift.io/cluster serverside-applied
```
**Через 1-2 хвилини перевіряємо сертифікат консолі:**
```bash
openssl s_client -connect "console-openshift-console.apps.$CLUSTER_DOMAIN:443" </dev/null 2>/dev/null | openssl x509 -noout -issuer -enddate -ext subjectAltName
```
**Очікуваний результат:**
```
issuer=C = US, O = Let's Encrypt, CN = YE1
notAfter=Mar 23 10:14:10 2027 GMT
X509v3 Subject Alternative Name:
    DNS:*.apps.dev.okd.devopsing.dev, DNS:api.dev.okd.devopsing.dev
```
**Перевіряємо сертифікат API, результат має бути таким самим:**
```bash
openssl s_client -connect "api.$CLUSTER_DOMAIN:6443" </dev/null 2>/dev/null | openssl x509 -noout -issuer -enddate -ext subjectAltName
```
Він оновлюється довше, бо кластер перезапускає API server. Вузол один, тому на кілька хвилин API стає недоступним. Команду повторюємо, поки не побачимо новий сертифікат.

**Видаляємо з kubeconfig внутрішні CA кластера:**
```bash
oc config unset clusters.$CLUSTER_NAME.certificate-authority-data
```
```
Property "clusters.dev.certificate-authority-data" unset.
```
**Повторюємо команду для спостереження, поки всі оператори не завершать оновлення:**
```bash
oc get clusteroperators
```
