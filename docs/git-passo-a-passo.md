# Git e GitHub — passo a passo (primeira vez)

> Escrito pelo Claude (Anthropic) a pedido de Ricardo. Use no PowerShell.

## 0. Instalar o git (uma vez)

O git ainda **não está instalado** nesta máquina.

```powershell
winget install --id Git.Git -e
```

Depois **feche e abra o PowerShell** (para ele enxergar o git) e confira com `git --version`.

## 1. Dizer ao git quem você é (uma vez)

```powershell
git config --global user.name  "Ricardo <sobrenome>"
git config --global user.email "<e-mail da conta GitHub ou o e-mail noreply do GitHub>"
```

Cada commit leva esse nome e e-mail. Se não quiser expor o e-mail pessoal, use o endereço
`...@users.noreply.github.com` (GitHub → Settings → Emails → "Keep my email addresses private").

## 2. Criar o repositório vazio no GitHub

No site: **New repository** → nome `observatorio-abc` → **sem** README, sem .gitignore, sem licença
(o projeto já tem os seus). Escolha Public ou Private.

## 3. Transformar a pasta em repositório e enviar

```powershell
cd C:\projetos\observatorio-abc

git init                      # cria o repositório (pasta oculta .git) — só uma vez
git branch -M main            # nome da branch principal
git status                    # mostra o que mudou (confira que data-raw/ NÃO aparece)
git add .                     # "prepara" todos os arquivos para o commit (respeita o .gitignore)
git commit -m "Estrutura inicial do pipeline + coletor do Caged"   # tira a "foto" do estado atual
git remote add origin https://github.com/ricardobuscariolli/observatorio-abc.git   # liga à cópia no GitHub
git push -u origin main       # envia; o GitHub pede login na primeira vez
```

## 4. Rotina do dia a dia

```powershell
git status                    # o que mudou?
git add .                     # preparar
git commit -m "mensagem curta dizendo o que mudou"
git push                      # enviar ao GitHub
git pull                      # trazer o que mudou no GitHub (ex.: dados que o Actions atualizou)
```

> **Importante:** depois que o workflow mensal começar a rodar, o GitHub vai commitar dados novos.
> Faça `git pull` **antes** de mexer no repositório local, senão o `git push` será recusado.

## 5. Ligar o e-mail de falha do workflow

GitHub → seu avatar → Settings → Notifications → seção **Actions** →
marque "Send notifications for failed workflows only" (e-mail). O alerta vai para o dono do repositório.

## 6. Primeiro teste do workflow

Aba **Actions** do repositório → "Atualizar dados" → **Run workflow**.
