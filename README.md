# Transcritor

Aplicativo de barra de menus para macOS que transcreve mensagens de voz e **vídeos** do WhatsApp Desktop. Ao passar o mouse sobre um áudio ou vídeo, aparece um botão **Transcrever** ao lado do balão. Nos áudios, o arquivo segue para a OpenRouter (`openai/whisper-large-v3-turbo`, idioma `pt`). Nos vídeos, o app extrai a faixa de áudio para um M4A temporário com AVFoundation, sem ffmpeg, envia só o áudio e apaga o temporário ao final. O texto aparece num popup ancorado, com parágrafos separados automaticamente e texto selecionável.

O Transcritor não modifica o WhatsApp, não envia mensagens e não usa injeção de código. Ele lê os balões pela API de Acessibilidade do macOS e consulta o banco local do WhatsApp em modo somente leitura.

## Requisitos

- macOS 14 ou superior, Apple Silicon (o build atual é arm64).
- WhatsApp Desktop instalado e aberto.
- Conta na [OpenRouter](https://openrouter.ai) com créditos para transcrições de áudio.
- Xcode Command Line Tools, apenas para compilar.

## Compilar e instalar

```bash
git clone https://github.com/guilhermerampazzo/transcritor.git
cd transcritor
./build.sh
mkdir -p ~/Applications
cp -R build/Transcritor.app ~/Applications/
open ~/Applications/Transcritor.app
```

O `build.sh` procura uma identidade Apple Development ou Developer ID no Keychain e assina com ela. Assim o requisito de código fica estável e o macOS mantém Acessibilidade e Acesso Total ao Disco entre atualizações. Sem identidade Apple, ele usa assinatura ad hoc e as permissões podem precisar ser reativadas depois de cada build.

## Configurar a chave da OpenRouter

O app procura a chave nesta ordem:

1. Variável de ambiente `OPENROUTER_API_KEY`.
2. Arquivo `~/Library/Application Support/Transcritor/openrouter.key`.

Para usar o arquivo (recomendado):

```bash
mkdir -p "$HOME/Library/Application Support/Transcritor"
chmod 700 "$HOME/Library/Application Support/Transcritor"
# digite a chave quando solicitado; ela não aparece no terminal
read -rs OPENROUTER_KEY && printf '%s' "$OPENROUTER_KEY" > "$HOME/Library/Application Support/Transcritor/openrouter.key" && chmod 600 "$HOME/Library/Application Support/Transcritor/openrouter.key" && unset OPENROUTER_KEY
```

O repositório não inclui chaves nem dados de usuário.

## Permissões

**Acessibilidade** é obrigatória para localizar os balões de voz e mostrar o botão sobre o WhatsApp. Na primeira abertura o app exibe um aviso com o atalho para Ajustes do Sistema → Privacidade e Segurança → Acessibilidade.

**Acesso Total ao Disco** é recomendado para o fluxo de um clique. Ele permite abrir `~/Library/Group Containers/group.net.whatsapp.WhatsApp.shared/ChatStorage.sqlite` em modo somente leitura e ler o arquivo `.opus` correspondente em `Message/Media`. O app só lê; não escreve no banco do WhatsApp. Libere em Ajustes do Sistema → Privacidade e Segurança → Acesso Total ao Disco.

### Modo alternativo sem Acesso Total ao Disco

Ao clicar em Transcrever sem essa permissão, o popup explica o que fazer e fica aberto. No WhatsApp, clique com o botão direito no áudio e escolha **Salvar em Downloads**. O Transcritor observa a pasta Downloads, detecta o arquivo novo (`.opus`, `.ogg`, `.m4a`, `.mp3`, `.wav`, `.flac` ou `.aac`), transcreve e mostra o resultado no mesmo popup. A cópia salva em Downloads não é apagada.

## Uso

1. Abra o WhatsApp Desktop e deixe-o em primeiro plano.
2. Passe o mouse sobre uma mensagem de voz. O botão verde **Transcrever** aparece à direita do balão (ou à esquerda, se não houver espaço).
3. Clique. O popup mostra o carregamento e depois o texto em parágrafos.
4. **Copiar** copia o texto formatado. **Refazer** é a única ação que faz uma nova chamada à OpenRouter. **X** fecha o popup. Clicar fora do popup também fecha.

O botão da barra de menus tem **Ativar**, **Desativar**, **Limpar tudo…** (apaga as transcrições salvas, compacta o banco e remove os temporários de vídeo, com confirmação e contagem do que foi removido), o status das permissões e **Sair**.

## Cache e privacidade

- Cada transcrição fica num SQLite local em `~/Library/Application Support/Transcritor/transcricoes.sqlite`, indexada pelo SHA-256 do áudio. O banco guarda texto, modelo, duração, custo e data. Os áudios não são copiados.
- Clicar duas vezes no mesmo áudio exibe o texto salvo, sem nova chamada de API e sem custo.
- O texto é formatado em parágrafos no próprio Mac, sem modelo adicional. A divisão respeita pontuação, quebras existentes e abreviações comuns em português e inglês.
- Só o áudio selecionado é enviado à OpenRouter. A chave fica fora do código, com permissão `0600`, e não aparece em logs nem na interface.
- O app não registra atalhos globais de teclado, não instala agentes de inicialização e só observa cliques globais enquanto o popup está aberto.

## Limitações

- O WhatsApp não tem API de plugins. O botão é um overlay desenhado sobre o app, e o texto aparece num popup ancorado, não dentro do layout interno do WhatsApp.
- O overlay só funciona com o WhatsApp em primeiro plano e depende dos rótulos de Acessibilidade em pt-BR ou inglês (`Mensagem de voz, Duração: …, HH:MM`). Se o WhatsApp mudar esses textos, o parser precisa de ajuste.
- Mensagens de voz enviadas pelo próprio usuário e alguns formatos de grupo podem não ser reconhecidos. Nesse caso, use o modo Salvar em Downloads.
- Áudios e vídeos ainda não baixados neste Mac não têm arquivo local. Abra-os no WhatsApp antes de transcrever.
- Vídeos sem faixa de áudio (GIFs e alguns encaminhados) exibem o aviso de que não há áudio para transcrever.
- Se existirem dois áudios com mesma duração, mesmo minuto e mesma direção, o app considera ambíguo e não envia nada.
- O custo de cada chamada é o da OpenRouter para o modelo escolhido. O `usage.cost` retornado pela API é guardado no cache.

## Créditos

Ícone do app e da barra de menus: CodeMaster ([codermaster.com.br/icone.svg](https://codermaster.com.br/icone.svg)). O logotipo é marca do seu titular e não é abrangido pela licença do código.

## Licença

MIT + NO CLAUDE License (MITNC-1.0), SPDX `LicenseRef-MITNC-1.0`. O texto oficial está em [the-shop/mitnc](https://github.com/the-shop/mitnc) e a cópia deste projeto está em [LICENSE](LICENSE), com copyright de Guilherme Rampazzo da Silva.

Em resumo: valem os termos permissivos da MIT para qualquer pessoa ou empresa, com uso comercial e modificações liberados, exceto para Anthropic, PBC, suas afiliadas, prestadores agindo em seu nome e sistemas operados para seu benefício, como Claude, Claude Code e crawlers da Anthropic. A licença é source-available, não é aprovada pela OSI e o GitHub a classifica como Other.
