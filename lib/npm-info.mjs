#!/usr/bin/env node
// Consulta o npm e avalia compatibilidade dos plugins do perfil com uma versão do DSH.
// Uso:
//   node npm-info.mjs versao [canal]            -> imprime a versão publicada no canal
//   node npm-info.mjs auditar <alvo> <perfilDir> -> audita os bundles do perfil
//
// Saída de "auditar": linhas legíveis em stdout e um JSON em stdout após a linha
// "---JSON---" com { bloqueados: [...], desconhecidos: [...] }.
// Código de saída: 0 sem bloqueio, 3 com bloqueio, 1 erro de uso ou de rede.

import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);
const REGISTRO = 'https://registry.npmjs.org/';

const semver = (() => {
  try {
    return require('/usr/local/lib/node_modules/@deepseek-ai/dsh/node_modules/semver');
  } catch {
    try {
      return require('semver');
    } catch {
      return null;
    }
  }
})();

async function pacote(nome) {
  const r = await fetch(REGISTRO + encodeURIComponent(nome).replace('%40', '@'));
  if (!r.ok) throw new Error(`${nome}: HTTP ${r.status}`);
  return r.json();
}

// Faixas declaradas: engines.dsh tem prioridade; senão, as dependências de par do DSH.
function requisitos(manifesto) {
  const dsh = manifesto.engines && manifesto.engines.dsh;
  if (dsh) return [dsh];
  const pares = Object.entries(manifesto.peerDependencies || {})
    .filter(([nome]) => nome.startsWith('@deepseek-ai/dsh'))
    .map(([, faixa]) => faixa);
  return [...new Set(pares)];
}

// O DSH avalia com pré-lançamentos liberados (um rc não pode ser reprovado só por ser rc).
function aceita(alvo, faixas) {
  if (!semver) return { ok: null, motivo: 'semver indisponível' };
  if (faixas.length === 0) return { ok: true, motivo: 'sem requisito declarado' };
  const falhas = faixas.filter((f) => !semver.satisfies(alvo, f, { includePrerelease: true }));
  return falhas.length === 0
    ? { ok: true, motivo: 'dentro da faixa' }
    : { ok: false, motivo: falhas.join(' ; ') };
}

async function comandoVersao(canal) {
  const j = await pacote('@deepseek-ai/dsh');
  const etiquetas = j['dist-tags'] || {};
  const escolhido = canal || (etiquetas.next && etiquetas.latest !== etiquetas.next ? 'next' : 'latest');
  const versao = etiquetas[escolhido];
  if (!versao) throw new Error(`canal "${escolhido}" não existe; canais: ${Object.keys(etiquetas).join(', ')}`);
  console.log(versao);
}

async function comandoAuditar(alvo, dirPerfil) {
  const fs = require('node:fs');
  const path = require('node:path');
  const manifestoPerfil = JSON.parse(fs.readFileSync(path.join(dirPerfil, 'package.json'), 'utf8'));
  const bundles = (manifestoPerfil.dsh && manifestoPerfil.dsh.profile && manifestoPerfil.dsh.profile.bundles) || [];
  const deps = manifestoPerfil.dependencies || {};

  const linhas = [];
  const bloqueados = [];
  const desconhecidos = [];

  for (const nome of bundles) {
    const especificado = deps[nome];
    // Bundle do núcleo: não está nas dependências do perfil, vem com a instalação.
    if (!especificado) {
      linhas.push({ nome, instalada: '-', veredito: 'núcleo', detalhe: 'vem com a instalação' });
      continue;
    }
    let instalada = null;
    try {
      instalada = JSON.parse(
        fs.readFileSync(path.join(dirPerfil, 'node_modules', nome, 'package.json'), 'utf8'),
      );
    } catch {
      linhas.push({ nome, instalada: '-', veredito: 'não instalado', detalhe: especificado || '' });
      desconhecidos.push(nome);
      continue;
    }

    // Fontes link:, file: e git não têm versão publicada para consultar.
    if (especificado && /^(link:|file:|github:|git\+|https?:)/.test(especificado)) {
      const aval = requisitos(instalada);
      const res = aceita(alvo, aval);
      const detalhe = res.ok === false ? res.motivo : 'fonte local, não publicada';
      linhas.push({ nome, instalada: instalada.version, veredito: res.ok === false ? 'BLOQUEADO' : 'ok', detalhe });
      if (res.ok === false) bloqueados.push({ nome, instalada: instalada.version, motivo: res.motivo, melhor: null });
      continue;
    }

    // Versão publicada mais nova que ainda aceita o alvo.
    let melhor = null;
    try {
      const meta = await pacote(nome);
      const candidatas = Object.keys(meta.versions).reverse();
      for (const v of candidatas) {
        if (!semver) break;
        if (!semver.prerelease(v) || semver.prerelease(instalada.version)) {
          const res = aceita(alvo, requisitos(meta.versions[v]));
          if (res.ok) {
            melhor = v;
            break;
          }
        }
      }
    } catch {
      melhor = null;
    }

    const res = aceita(alvo, requisitos(instalada));
    const veredito = res.ok === false ? 'BLOQUEADO' : 'ok';
    linhas.push({
      nome,
      instalada: instalada.version,
      veredito,
      detalhe: res.ok === false ? `exige ${res.motivo}` : 'dentro da faixa',
      melhor: melhor && melhor !== instalada.version ? melhor : null,
    });
    if (res.ok === false) {
      bloqueados.push({ nome, instalada: instalada.version, motivo: res.motivo, melhor });
    }
  }

  const largura = Math.max(...linhas.map((l) => l.nome.length), 10);
  for (const l of linhas) {
    const extra = l.melhor ? `  (publicada que aceita: ${l.melhor})` : '';
    console.log(`${l.veredito.padEnd(10)} ${l.nome.padEnd(largura)} ${String(l.instalada).padEnd(10)} ${l.detalhe}${extra}`);
  }
  console.log('---JSON---');
  console.log(JSON.stringify({ alvo, total: linhas.length, bloqueados, desconhecidos }));
  process.exitCode = bloqueados.length ? 3 : 0;
}

const [comando, a, b] = process.argv.slice(2);
if (comando === 'versao') {
  comandoVersao(a).catch((e) => {
    console.error('ERRO:', e.message);
    process.exit(1);
  });
} else if (comando === 'auditar' && a && b) {
  comandoAuditar(a, b).catch((e) => {
    console.error('ERRO:', e.message);
    process.exit(1);
  });
} else {
  console.error('uso: npm-info.mjs versao [canal] | npm-info.mjs auditar <alvo> <dirPerfil>');
  process.exit(1);
}
