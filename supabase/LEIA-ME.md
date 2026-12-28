# Impressão automática de pedidos

Cada pedido enviado pelo cardápio é gravado no banco da loja. O painel em `/painel`, aberto no computador ligado à impressora térmica, recebe o pedido e imprime na hora. O pedido não passa mais pelo WhatsApp. Se o banco não estiver configurado, o cardápio volta a mandar os pedidos pelo WhatsApp. Se o envio falhar, o cliente vê o aviso e pode tentar de novo ou mandar pelo WhatsApp.

O comprovante termina com o que falta fazer: **RECEBER R$ X NA ENTREGA** (ou **NO BALCÃO**), **PAGO NO PIX** ou, quando o cliente não compartilhou a localização, **TAXA A CONFIRMAR · CHAMAR O CLIENTE**. Na lista do painel, o link **WhatsApp do cliente** abre a conversa com ele.

## 1. Criar o banco (uma vez)

1. Crie uma conta grátis em https://supabase.com com o e-mail da loja.
2. Crie um projeto chamado `fabi-burguer`, na região **South America (São Paulo)**. Guarde a senha do banco.
3. No projeto, abra **SQL Editor**, cole todo o arquivo `supabase/pedidos.sql` e clique em **Run**.
4. Em **Authentication > Users > Add user**, crie o login da loja, com e-mail e uma senha forte.
5. Em **Authentication > Sign In / Providers**, desligue **Allow new users to sign up**.
6. Volte ao SQL Editor e rode a linha abaixo, trocando pelo e-mail do passo 4:
   ```sql
   insert into public.equipe (user_id) select id from auth.users where email = 'email-da-loja@exemplo.com' on conflict do nothing;
   ```
7. Abra **Project Settings > API Keys** e copie a **Publishable key** (`sb_publishable_...`). Em **Data API**, copie a **Project URL**.
8. Coloque as duas em `pedidos-config.js`, publique o site e confira se `/painel` mostra a tela de login.

**Nunca coloque no site a secret key nem a `service_role`.** A publishable key é pública: com ela, um visitante só lê o cardápio e o status da loja. Os pedidos entram pela função `pix`, que confere tudo, e ninguém de fora consegue ler.

## 2. Preparar o computador Windows (uma vez)

1. Instale o driver da impressora térmica e defina-a como **impressora padrão** do Windows.
2. Nas preferências da impressora, escolha o papel em rolo de **80 mm** (ou 58 mm).
3. Crie um atalho na área de trabalho com este destino, em uma linha só. Use o **Microsoft Edge**, que já vem no Windows e tem vozes naturais em português:
   ```
   "C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe" --user-data-dir="C:\PainelFabi" --kiosk-printing --autoplay-policy=no-user-gesture-required --app=https://fabi-burguer.vercel.app/painel
   ```
   - `--kiosk-printing` imprime direto na impressora padrão, sem a janela de confirmação.
   - `--autoplay-policy=no-user-gesture-required` deixa o painel tocar o som e falar sem precisar de um clique antes.
   - Com o Chrome também funciona: troque o começo por `"C:\Program Files\Google\Chrome\Application\chrome.exe"`.
   - `--user-data-dir` abre uma janela separada do navegador, para as opções funcionarem mesmo com o navegador já aberto.
4. Na primeira vez, abra o painel **sem** o atalho, clique em **Imprimir teste** e, na janela de impressão, deixe as **margens em Nenhuma** e desmarque **Cabeçalhos e rodapés**. O Chrome guarda essas escolhas.
5. Entre com o login da loja, escolha o papel e deixe **Imprimir automaticamente** ligado.
6. Para abrir o painel junto com o Windows: tecle `Win + R`, digite `shell:startup` e copie o atalho para essa pasta.
7. Em **Configurações > Energia**, deixe o computador **nunca suspender** durante o expediente.

### Impressão pelo programa (impressora "Generic / Text Only")

Use quando a impressora só funciona com o driver **Generic / Text Only** do Windows, como a **Goldensky POS80** em computador com processador **ARM** (é assim que o iFood imprime). O navegador não consegue mandar o comprovante direto para esse driver: ele converte a página e sai cheio de símbolos (`[Content_Types].xml`, `PK`...). Por isso, um programa pequeno fica aberto no computador, recebe o comprovante pronto do painel e entrega à impressora sem conversão.

**Uma vez, no computador da loja:**

**Jeito rápido:** com a impressora ligada no USB, abra o **PowerShell** (tecla Windows, digite PowerShell, Enter), cole o comando abaixo e tecle Enter. Ele pede permissão de administrador (clique em **Sim**), cria a impressora Text Only se não existir, imprime um teste, instala o programa, cria os atalhos e impede o computador de suspender. Depois é só fazer a parte **No painel**.

```
[Net.ServicePointManager]::SecurityProtocol='Tls12'; iex ((New-Object Net.WebClient).DownloadString('https://fabi-burguer.vercel.app/impressora/instalar.ps1'))
```

**Ou, passo a passo:**

1. **Instale a impressora com o driver Generic / Text Only** (se ainda não estiver, como no iFood): **Configurações > Bluetooth e dispositivos > Impressoras e scanners > Adicionar dispositivo > Adicionar manualmente > Adicionar uma impressora local ou de rede com configurações manuais**. Em **Usar uma porta existente**, escolha **USB001 (Porta de impressora virtual para USB)**. Em **Fabricante**, **Generic**; em **Impressoras**, **Generic / Text Only**. Dê o nome **POS80**.
2. **Baixe o programa** em https://fabi-burguer.vercel.app/impressora/fabi-impressora.ps1 e salve em `C:\PainelFabi\fabi-impressora.ps1` (crie a pasta se precisar).
3. **Crie o atalho do programa**: botão direito na área de trabalho > **Novo > Atalho**, com este destino, em uma linha só, e o nome **Fabi Burguer - impressão**:
   ```
   powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Minimized -File "C:\PainelFabi\fabi-impressora.ps1"
   ```
4. Abra o atalho. Abre uma janela azul escrita **Impressora: POS80**. Deixe aberta (pode minimizar). Se tiver mais de uma impressora Text Only, acrescente `-Impressora "POS80"` no fim do destino.
5. Para abrir junto com o Windows, copie esse atalho também para a pasta `shell:startup` (tecle `Win + R` e digite `shell:startup`).

**No painel:**

1. Em **Impressora**, escolha **Programa de impressão (Text Only)**. Deve aparecer, em verde, **Programa conectado · POS80**.
2. Na primeira vez, o navegador (Chrome ou Edge) pergunta se o site pode **acessar apps e serviços neste dispositivo**: clique em **Permitir**. Se clicar em Bloquear sem querer, o painel avisa; clique no ícone de informações do site (no alto da janela) e mude para Permitir.
3. Em **Formato**, deixe **Imagem** (sai com acentos e o QR da localização) e clique em **Imprimir teste**. Se sair um comprovante bonito, pronto. Se sair símbolos ou nada, escolha **Só texto**: sai sem acentos e sem o QR da localização, mas funciona em qualquer impressora térmica.

**Sem papel, tampa aberta ou impressora desligada** (programa versão 3 ou mais nova): o painel espera o comprovante sair da fila do Windows. Se ficar parado por 25 segundos, aparece a faixa vermelha, a voz avisa, e o pedido volta para **Aguardando impressão** e sai sozinho quando a impressora voltar.

Se o programa estiver fechado quando chegar um pedido, aparece uma faixa vermelha, a voz avisa e o pedido fica **Aguardando impressão**: ao abrir o programa, ele sai sozinho em até 15 segundos. O programa só aceita pedidos do painel da Fabi Burguer e só escuta o próprio computador.

**Atualizar o programa** (quando houver versão nova): feche a janela azul **Fabi Burguer - impressão**, cole no PowerShell o comando abaixo e abra o atalho **Fabi Burguer - impressão** de novo. A janela mostra a versão.

```
[Net.ServicePointManager]::SecurityProtocol='Tls12'; (New-Object Net.WebClient).DownloadFile('https://fabi-burguer.vercel.app/impressora/fabi-impressora.ps1', 'C:\PainelFabi\fabi-impressora.ps1')
```

### Impressão por USB direto (sem driver)

Use quando o driver da impressora não funciona no computador. Por exemplo, a **Goldensky** não tem driver para Windows em processador **ARM**: sem ele, o comprovante sai cheio de símbolos (`[Content_Types].xml`, `PK`...). Nesse modo, o painel desenha o comprovante como imagem e manda direto pelo cabo USB, nos comandos ESC/POS que as impressoras térmicas entendem. Funciona no **Edge** e no **Chrome**.

**Uma vez, trocar o driver USB da impressora para WinUSB:**

1. Ligue a impressora no USB.
2. Clique com o botão direito no menu Iniciar e abra o **Gerenciador de Dispositivos**.
3. Ache a impressora. Ela costuma aparecer em **Controladores USB (barramento serial universal)** como **Suporte para impressora USB**, ou em **Filas de impressão**, **Impressoras** ou **Outros dispositivos**. Para ter certeza, desligue e ligue o cabo: o item que some e volta é ela.
4. Botão direito nela > **Atualizar driver** > **Procurar drivers no meu computador** > **Permitir que eu escolha em uma lista de drivers disponíveis**.
5. Se aparecer uma lista de tipos, escolha **Dispositivos USB (Universal Serial Bus)**. Em **Fabricante**, escolha **WinUsb Device**; em **Modelo**, **WinUsb Device**. Clique em **Avançar** e confirme o aviso.
6. Se **WinUsb Device** não aparecer, use o programa **Zadig** (https://zadig.akeo.ie): em **Options**, marque **List All Devices**, escolha a impressora, deixe **WinUSB** e clique em **Replace Driver**.
7. Em **Configurações > Impressoras e scanners**, remova a impressora que imprimia os símbolos, para nenhum programa mandar nada para ela.

Depois disso, a impressora só imprime pelo painel. Para desfazer, no Gerenciador de Dispositivos, clique com o botão direito nela > **Desinstalar dispositivo** e ligue o cabo de novo.

**No painel:**

1. Em **Impressora**, escolha **USB direto (sem driver)**.
2. Clique em **Conectar impressora USB** e escolha a impressora na lista (o nome costuma ter *POS*, *Printer* ou a marca).
3. Clique em **Imprimir teste**.

O painel lembra a impressora e reconecta sozinho ao abrir e quando o cabo é ligado de novo. Se a impressora estiver desligada quando chegar um pedido, aparece uma faixa vermelha, a voz avisa e o pedido fica como **Aguardando impressão**: quando a impressora volta, ele sai sozinho. Se tiver guilhotina, o papel é cortado no fim.

Se aparecer *"O Windows ainda está usando o driver antigo"*, refaça a troca para WinUSB e conecte de novo. Se o painel conectar e nada sair, me avise o modelo da impressora: alguns modelos usam comandos diferentes.

## 3. No dia a dia

### Abrir, fechar e pausar a loja

No topo do painel, em **Loja no site**:

- **Horário automático**: o site abre e fecha sozinho, no horário configurado. É o modo normal.
- **Abrir agora**: abre o site mesmo fora do horário, até meia-noite. Tocado depois das 23h ou de madrugada, vale por 3 horas. Depois volta sozinho ao automático.
- **Fechar agora**: fecha o site mesmo dentro do horário, até as 6h da manhã seguinte. Depois volta sozinho ao automático. Para fechar vários dias (férias), use **Pausar** com **até eu retomar**.
- **Pausar**: para de aceitar pedidos por 15 min, 30 min, 1 hora ou até você retomar. Use quando a cozinha lotar. Com prazo, volta sozinho ao horário automático.

O site confere o status a cada minuto. Se o banco estiver fora do ar, o site segue só o horário.

**Só vender com este painel aberto:** com essa opção ligada (é o normal), o site pausa os pedidos quando nenhum painel dá sinal por 10 minutos, porque ninguém os imprimiria. Ao abrir o painel, os pedidos voltam em até 1 minuto. Abra o painel antes das 19h.

**Horário de funcionamento:** o site e a função leem da tabela `loja`, coluna `horarios` (0 = domingo … 6 = sábado). Para mudar, altere lá pelo SQL Editor. O `horarios` do `CFG` no `index.html` é só reserva.

### Cardápio

Na aba **Cardápio** do painel:

- **Disponível / Esgotado:** um toque tira o item do site. Outro toque devolve.
- **Editar:** muda nome, categoria, preço e descrição.
- **Opções:** sabores de suco, tipos de refrigerante, tamanhos. O cliente precisa escolher uma antes de adicionar. Cada opção pode ter acréscimo de preço e ficar esgotada sozinha, direto na lista.
- **Adicionar item** e **Excluir item.** A exclusão pede um segundo toque.

O site confere o cardápio a cada minuto e de novo na hora de enviar o pedido. Se algo esgotou, sai do carrinho do cliente com um aviso. As fotos continuam ligadas ao nome original do item, mesmo depois de renomear. Item novo aparece sem foto.

O bloco `menu-dados` do `index.html` virou reserva: só aparece se o site não conseguir ler o banco.

### Promoção

**Desligada desde 26 de dezembro de 2026** (`promoPct: 0` e `PROMO_PCT = 0`). Foi a promoção de Natal: 10% de desconto nos itens a partir de R$ 50.

Ligada, pedidos com itens a partir do valor mínimo ganham a porcentagem de desconto nos itens. A taxa de entrega não entra na conta nem no desconto. O site mostra a promoção no topo e, no carrinho, quanto falta para ganhar. O pedido no painel e na impressão traz a linha **Desconto (promoção)**, e o total já vem com o desconto. Ao ligar de novo, inclua a regra em `termos.html`.

Para mudar o valor mínimo ou a porcentagem, altere `promoMin` e `promoPct` no `CFG` do `index.html` **e** `PROMO_MIN` e `PROMO_PCT` em `supabase/functions/pix/calculo.js`, depois publique a função `pix` de novo. Os dois precisam ficar iguais: se ficarem diferentes, o Pix pelo site recusa o pedido. Para desligar, use `0` na porcentagem nos dois lugares.

### Tema de Ano Novo

O cardápio ganha um fio dourado sob o cabeçalho, um brilho dourado no logo, uma foto de fundo com fogos (`fotos/hero-ano-novo.webp` e, no celular, `fotos/hero-ano-novo-800.webp`), fogos pequenos animados no banner e a frase "Feliz 2027! Boas entradas da Fabi Burguer." O ano da frase muda sozinho: em dezembro mostra o ano que vem; em janeiro, o ano que começou. Com `anoNovo: "auto"` no `CFG` do `index.html`, o tema liga sozinho de 26 de dezembro a 6 de janeiro (horário de Belém) e some depois, sem precisar mexer. Use `true` para deixar sempre ligado ou `false` para desligar. Para ver como fica fora da época, abra o site com `?anonovo=1` no fim do endereço; `?anonovo=0` mostra sem o tema. Os fogos param quando o banner sai da tela, e quem pede "reduzir movimento" no celular vê o tema sem fogos.

### Voz

Com **Voz ao chegar** ligado, o painel fala, por exemplo: *"Pedido novo! Número 4821, para entrega. 49 reais e 50, já pago no Pix."* Em **Voz**, escolha quem fala; o painel toca um exemplo ao trocar. A escolha fica salva no computador.

As vozes mais naturais são as do **Microsoft Edge**: *Francisca*, *Thalita* e *Antonio (natural)*. No Chrome, a melhor é *Google português do Brasil*. As vozes do Windows (*Maria*, *Daniel*) são as mais robóticas. As naturais precisam de internet. Se aparecer a faixa amarela **O navegador bloqueou o som e a voz**, clique em **Ativar som e voz**, ou abra o painel pelo atalho acima.

**Por cima dos outros sons:** com o **programa de impressão** aberto (versão 2 ou mais nova), quando chega um pedido ele abaixa os outros sons do computador (música, vídeo, iFood) para 15% do volume deles, deixa o painel no volume máximo e sobe o volume geral do Windows para pelo menos 60% se estiver mais baixo ou mudo. Quando a voz termina, tudo volta como estava. Se alguém mexer num volume durante o aviso, esse volume fica como a pessoa deixou. Para mudar as porcentagens, acrescente no destino do atalho do programa `-NivelOutros 15` e `-VolumeMinimo 60`; com `-VolumeMinimo 0` ele não mexe no volume geral.

Isso só funciona com o painel aberto pelo atalho **Painel Fabi Burguer** (janela própria do navegador). Se o painel estiver numa aba do mesmo Chrome que toca música, a música não abaixa.

### Pedidos

- Deixe a impressão automática ligada em **um computador só**. Dois painéis não imprimem o mesmo pedido, mas o pedido pode sair no computador errado.
- A bolinha no topo mostra a conexão: verde é conectado; amarelo está reconectando. Além do tempo real, o painel procura pedidos novos a cada 20 segundos.
- Pedidos que chegaram com o painel fechado aparecem na lista. Os da última hora imprimem sozinhos ao abrir.
- **Atrasado:** pedido com mais de 1 hora sem imprimir fica no alto da tela, em vermelho e com aviso de voz, por até 4 dias. Veja se o cliente foi atendido e toque em **Imprimir** ou **Já resolvi**.
- **Cancelar pedido** fica nos detalhes e pede um segundo toque. O pedido sai do total vendido. Se já foi pago no Pix, faça a devolução no app do Mercado Pago: o painel não devolve dinheiro. Pix devolvido por lá aparece como cancelado sozinho.
- Pedidos feitos em `?aberto=1` aparecem na lista como **TESTE**, sem som e sem imprimir sozinhos. Para ver no papel, toque em **Imprimir**.
- Os pedidos ficam 30 dias no banco e depois são apagados automaticamente. Para mudar o prazo, altere `supabase/pedidos.sql` e a Política de Privacidade juntos.
- Para evitar abuso, o banco recusa, a cada 10 minutos, mais de 4 pedidos do mesmo telefone, mais de 10 da mesma conexão e mais de 120 no total.
- **Cópia de segurança:** o plano grátis do Supabase não guarda cópias. No fim do painel, toque em **Baixar cópia** uma vez por semana. O arquivo tem dados de clientes: guarde em lugar seguro.

### Entregador

O entregador abre `https://fabi-burguer.vercel.app/entregador` no celular e entra com o **mesmo login da loja**. Atenção: quem tem esse login também consegue abrir o painel completo (cardápio, loja, vendas).

- Aparecem as entregas das últimas 12 horas que já podem sair. Pix só aparece depois de pago. Retirada no balcão não aparece. Pedido cancelado some, e se ele já estava na rota aparece uma faixa vermelha avisando para não entregar.
- **Melhor rota:** a página põe as paradas na ordem de menor tempo pelas ruas, calculado pelo OSRM com tempo de carro. Até 12 paradas, testa todas as ordens possíveis. Com mais de 12, usa uma conta aproximada. Se o OSRM não responder, faz uma conta pela linha reta e avisa na tela.
- **Começar a rota de:** **Loja**, **Última entrega** ou **Onde estou** (pede a localização do celular). **Voltar para a loja no fim** já vem marcado e entra na conta da melhor ordem.
- O botão vermelho **Ir para a parada 1** abre o Google Maps já navegando. Cada parada também tem **Google Maps**, **Waze**, **Ligar**, **WhatsApp** e o que cobrar: troco, maquininha ou "já pago no Pix".
- **Entregue:** tira a parada da rota, e a rota passa a sair desse endereço. Dá para desfazer. Quando todas são entregues, a próxima rota volta a sair da loja. Fica guardado só naquele celular, não no banco: outro celular não vê.
- **Deixar fora desta saída:** tira da rota um pedido que ainda não está pronto ou que vai com outro entregador.
- Pedido sem localização vai para **Sem localização no mapa**, com endereço e telefone.
- Para ver como funciona sem login, com pedidos de mentira: `/entregador?demo=1`. Pedidos de teste (`?aberto=1`) só aparecem em `/entregador?teste=1`.
- O endereço da loja usado na rota está em `LOJA`, no começo do script do `entregador.html`. Se a loja mudar de lugar, mude lá também, além do `index.html` e do `calculo.js`.

## 4. Pix pelo Mercado Pago

Com `pixOnline: true` no `index.html`, o Pix é cobrado pelo Mercado Pago:

1. O cliente toca em continuar e o site chama a função `pix` no Supabase.
2. A função confere os preços, os esgotados e as opções com o cardápio do banco, recusa o pedido se o total for diferente do que o cliente viu, cria o pedido como **aguardando Pix** e gera a cobrança, válida por 30 minutos.
3. O cliente paga no app do banco. O Mercado Pago avisa a função, que confere o pagamento direto na API antes de marcar como **pago**.
4. Só então o painel fala e imprime. O comprovante sai com **PAGO NO PIX**.

Dinheiro, cartão de crédito e cartão de débito passam pela mesma função (`pix/pedido`), com as mesmas conferências, e imprimem e são anunciados na hora.

Na tela do Pix, o cliente pode trocar para **cartão ou dinheiro**: a função cancela a cobrança no Mercado Pago antes, para ninguém pagar duas vezes.

A função também recusa pedido com a loja fechada, fora do raio ou com taxa menor que a possível para a localização. Se mudar preço por km, raio, distância grátis ou coordenadas no `CFG` do `index.html`, mude também `ENTREGA` em `supabase/functions/pix/calculo.js` e publique a função.

**Configuração (uma vez):**

- Em **Edge Functions > Secrets**, o secret `MP_ACCESS_TOKEN` guarda o Access Token do Mercado Pago. Nunca coloque esse token no site nem no GitHub.
- Opcional: `MP_PAYER_EMAIL`, o e-mail enviado ao Mercado Pago como pagador (o site não pede e-mail ao cliente).
- O aviso de pagamento vai para `https://<projeto>.supabase.co/functions/v1/pix/webhook`, definido em cada cobrança. Não é preciso configurar webhook no painel do Mercado Pago.
- Para conferir o token: abra `https://<projeto>.supabase.co/functions/v1/pix/saude`. O certo é `"mp":"ok","pix":true`.
- A conta do Mercado Pago precisa ter uma chave Pix cadastrada.

**Ao mudar preços:** use a aba **Cardápio** do painel. A função lê o banco na hora.

**Ao trocar o token** (por exemplo, depois de renovar as credenciais): atualize `MP_ACCESS_TOKEN` em **Edge Functions > Secrets**. Não precisa publicar de novo.

## Limites

- No modo **Pelo Windows**, a impressão é feita pelo navegador com o driver da impressora, sem corte automático nem gaveta. No modo **USB direto**, o painel corta o papel quando a impressora tem guilhotina; a gaveta não é acionada.
- No plano grátis, o Supabase pausa projetos sem uso por uma semana. Pedidos contam como uso; se a loja ficar fechada por muito tempo, confira se o projeto está ativo.
