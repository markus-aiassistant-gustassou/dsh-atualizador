#!/usr/bin/env node
// Ramos próprios do fork do deepseek-harness que precisam ser reaplicados
// quando uma versão nova do DSH sai.
//
// Uso:
//   node ramos.mjs listar <versao-alvo>         -> ramos à frente do master e se já estão no alvo
//   node ramos.mjs migrar <versao-alvo> [ramo]  -> aplica os commits de cada ramo sobre o alvo
//
// "listar" consulta a API do GitHub (sem token, com aviso, não interrompe) e
// compara cada ramo com o master do upstream e com a tag dsh-v<alvo>.
// "migrar" opera num clone descartável em /tmp, não publica nada e imprime o
// comando de push quando tudo aplica limpo.
//
// Código de saída: 0 tudo ok ou nada a migrar; 1 uso/erro; 2 conflito ao migrar.

import { existsSync, mkdtempSync, readFileSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const FORK = 'markus-aiassistant-gustassou/deepseek-harness';
const UPSTREAM = 'deepseek-ai/deepseek-harness';
const TOKEN_FILE = '/root/Ambiente/.gh-token.json';
const GIT_SSH =
  'ssh -i /root/Ambiente/.ssh-dsh/id_ed25519 ' +
  '-o UserKnownHostsFile=/root/Ambiente/.ssh-dsh/known_hosts ' +
  '-o StrictHostKeyChecking=no -o IdentitiesOnly=yes';
const GIT = ['-c', 'user.name=Markus AI Assistant', '-c', 'user.email=aiassistantmarkus@gmail.com'];

function token() {
  try {
    const j = JSON.parse(readFileSync(TOKEN_FILE, 'utf8'));
    return typeof j.token === 'string' && j.token ? j.token : null;
  } catch {
    return null;
  }
}

async function api(path) {
  const t = token();
  if (!t) return { error: 'sem token do GitHub em ' + TOKEN_FILE };
  try {
    const r = await fetch('https://api.github.com/' + path, {
      headers: { Authorization: 'Bearer ' + t, 'User-Agent': 'dsh-atualizador' },
    });
    if (!r.ok) return { error: 'HTTP ' + r.status };
    return { data: await r.json() };
  } catch (e) {
    return { error: e.message };
  }
}

function git(args, cwd) {
  return execFileSync('git', [...GIT, ...args], {
    cwd,
    encoding: 'utf8',
    env: { ...process.env, GIT_SSH_COMMAND: GIT_SSH, GIT_TERMINAL_PROMPT: '0' },
    stdio: ['ignore', 'pipe', 'pipe'],
  }).trim();
}

async function shaDaTag(alvo) {
  const r = await api(`repos/${UPSTREAM}/git/ref/tags/dsh-v${alvo}`);
  if (r.error || !r.data.object) return null;
  if (r.data.object.type === 'tag') {
    const d = await api(`repos/${UPSTREAM}/git/tags/${r.data.object.sha}`);
    return (d.data && d.data.object && d.data.object.sha) || null;
  }
  return r.data.object.sha;
}

async function listar(alvo) {
  const ramos = await api(`repos/${FORK}/branches?per_page=100`);
  if (ramos.error) {
    console.log(`Aviso: não foi possível consultar o GitHub (${ramos.error}); ramos próprios não verificados.`);
    return 0;
  }
  const baseAlvo = await shaDaTag(alvo);
  const proprios = (ramos.data || []).filter((b) => b.name !== 'master' && b.name !== 'main');
  if (proprios.length === 0) {
    console.log('Ramos próprios no fork: nenhum.');
    return 0;
  }
  console.log(`Ramos próprios no fork (${FORK}), contra a tag dsh-v${alvo}:`);
  let precisa = 0;
  for (const b of proprios) {
    const sha = b.commit.sha;
    // A tag do upstream não mora no fork; o compare aceita as duas pontas quando
    // a base está no fork, então o alvo vem de lá. Sem compare, segue para a
    // comparação com o master e marca "não confirmado".
    const contraAlvo = baseAlvo ? await api(`repos/${FORK}/compare/${baseAlvo}...${sha}`) : {};
    if (contraAlvo.data && contraAlvo.data.status === 'ahead') {
      console.log(
        `  - ${b.name}: ${sha.slice(0, 8)} já está no alvo (${contraAlvo.data.ahead_by} commit(s) acima da tag dsh-v${alvo}); não precisa migrar`,
      );
      continue;
    }
    const cmp = await api(`repos/${UPSTREAM}/compare/master...${sha}`);
    if (cmp.error || !cmp.data || cmp.data.status === 'identical' || cmp.data.status === 'behind') {
      console.log(`  - ${b.name}: ${sha.slice(0, 8)} sem commits próprios acima do master; ignorado`);
      continue;
    }
    const data = (cmp.data.commits && cmp.data.commits[0] && cmp.data.commits[0].commit.author.date) || '';
    const status = cmp.data.status === 'diverged' ? 'divergido do master' : 'à frente do master';
    console.log(
      `  - ${b.name}: ${sha.slice(0, 8)} ${data.slice(0, 10)} ${cmp.data.ahead_by} commit(s) próprios (${status}); precisa migrar`,
    );
    precisa += 1;
  }
  if (precisa > 0) {
    console.log('Para migrar: node lib/ramos.mjs migrar ' + alvo + ' <nome-do-ramo>');
  }
  return 0;
}

function clonar(work) {
  const repo = join(work, 'repo');
  git(['clone', '--no-checkout', `https://github.com/${FORK}.git`, repo], work);
  return repo;
}

async function migrar(alvo, apenas) {
  const work = mkdtempSync(join(tmpdir(), 'dsh-migrar-'));
  console.log('clone descartável: ' + work);
  let repo;
  try {
    repo = clonar(work);
  } catch (e) {
    console.log('ERRO: ' + e.message);
    return 1;
  }
  try {
    git(
      [
        'fetch',
        '--depth',
        '1',
        `https://github.com/${UPSTREAM}.git`,
        `refs/tags/dsh-v${alvo}:refs/tags/dsh-v${alvo}`,
      ],
      repo,
    );
  } catch (e) {
    console.log('ERRO: tag dsh-v' + alvo + ' não encontrada no upstream: ' + e.message);
    return 1;
  }
  const base = 'dsh-v' + alvo;
  // Commits próprios: os que estão no ramo e não no master do upstream.
  const lista = git(['branch', '-r'], repo)
    .split('\n')
    .map((l) => l.trim().replace(/^\*\s*/, ''))
    .filter((n) => n && n !== 'origin/HEAD -> origin/master' && n !== 'origin/master' && n !== 'origin/main')
    .map((n) => n.replace(/^origin\//, ''));
  const alvos = apenas ? lista.filter((n) => n === apenas) : lista;
  if (apenas && alvos.length === 0) {
    console.log(`ERRO: ramo "${apenas}" não existe no fork.`);
    return 1;
  }
  if (alvos.length === 0) {
    console.log('Nenhum ramo próprio para migrar.');
    return 0;
  }
  let houveConflito = false;
  for (const ramo of alvos) {
    try {
      git(['checkout', '-B', `migracao/${ramo}-${alvo}`, base], repo);
      const commits = git(['log', '--reverse', '--format=%H', `origin/master..origin/${ramo}`], repo)
        .split('\n')
        .filter(Boolean);
      if (commits.length === 0) {
        console.log(`- ${ramo}: sem commits próprios; ignorado.`);
        continue;
      }
      let conflito = null;
      for (const c of commits) {
        try {
          git(['cherry-pick', '--no-commit', '--allow-empty', c], repo);
        } catch {
          conflito = c;
          const emConflito = git(['diff', '--name-only', '--diff-filter=U'], repo).split('\n').filter(Boolean);
          console.log(`- ${ramo}: CONFLITO no commit ${c.slice(0, 8)}`);
          for (const f of emConflito) console.log('    ' + f);
          try {
            git(['cherry-pick', '--abort'], repo);
          } catch {
            /* nada a abortar */
          }
          break;
        }
      }
      if (conflito) {
        houveConflito = true;
        continue;
      }
      if (git(['diff', '--cached', '--name-only'], repo) === '') {
        console.log(`- ${ramo}: commits próprios não mudam nada em ${base}; ignorado.`);
        continue;
      }
      git(['commit', '-m', `migra ${ramo} para dsh-v${alvo}`], repo);
      const branch = `migracao/${ramo}-${alvo}`;
      console.log(`- ${ramo}: aplicado limpo (${commits.length} commit(s)) -> ${branch}`);
      console.log(`  para publicar: git -C ${repo} push origin HEAD:refs/heads/${branch}`);
    } catch (e) {
      houveConflito = true;
      console.log(`- ${ramo}: ERRO: ${e.message}`);
    }
  }
  if (houveConflito) {
    console.log('Houve conflito: o clone ficou em ' + work + ' para inspeção.');
    return 2;
  }
  return 0;
}

const [comando, a, b] = process.argv.slice(2);
if (comando === 'listar' && a) {
  listar(a).catch((e) => {
    console.log('ERRO: ' + e.message);
    process.exit(1);
  });
} else if (comando === 'migrar' && a) {
  migrar(a, b).catch((e) => {
    console.log('ERRO: ' + e.message);
    process.exit(1);
  });
} else {
  console.log('uso: ramos.mjs listar <versao-alvo> | ramos.mjs migrar <versao-alvo> [ramo]');
  process.exit(1);
}
