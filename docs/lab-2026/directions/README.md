# Tokenroom · Uso e atualização

Abra [a comparação local](index.html) com os arquivos do repositório. As teclas 1, 2 e 3 alternam as direções. As setas mudam a tela e R troca o cenário. As imagens anteriores vêm de `docs/images/ui-overhaul`. Para Modelos, Skills e Planos, a referência é a área de origem indicada na legenda. Os exemplos de custos, previsões e compatibilidade são ilustrativos.

## O que muda no aplicativo

- Cada provedor habilitado tem uma consulta em execução e pode receber uma nova solicitação manual agrupada. Uma consulta ao Cursor pode continuar enquanto a leitura local do Claude ou uma atualização isolada de outro provedor termina. Cada tarefa verifica o intervalo mínimo e o prazo de nova tentativa antes de chamar o cliente.
- Uma atualização do limite de cinco horas do Codex preserva a data da semana. A linha de status do Claude segue a mesma regra. Uma leitura mais antiga de um limite não substitui uma observação local mais recente do mesmo limite. A previsão usa a idade da janela quando disponível. Registros antigos continuam usando a data do provedor.
- O iPhone distingue a resposta do Mac da confirmação de cada provedor. Os dados da resposta acompanham os envios existentes no iCloud privado. Uma restrição de frequência informa quando nova tentativa fica permitida. Esse horário pode anteceder a próxima consulta programada. O app separa o horário de criação do pacote do horário de medição.
- Diferenças de relógio de até dez minutos preservam a compatibilidade. Acima disso, a leitura fica marcada como desatualizada. O cache mantém a data de quando a lista de fontes foi lida por completo, mesmo se uma consulta parcial trouxer uma medição mais nova.

## O que permanece como proposta

As três direções exploram a mesma jornada. A Nativa prioriza consumo e renovação. Inteligência destaca a consequência para a sessão. Observatório oferece mais espaço ao histórico e à comparação simultânea. Os laboratórios de notícias, modelos, skills e combinações de planos são protótipos com dados de demonstração.

A frequência automática, o acesso às contas e as permissões permanecem os mesmos. Modelos sem sinal local verificável dependem da resposta do provedor. A velocidade de entrega entre aparelhos depende também do iCloud e do sistema operacional. Para medir o tempo de ponta a ponta, registre em aparelhos físicos o momento de uma mudança controlada, da captura no Mac, do envio, da recepção e da apresentação em cada destino. Compare as distribuições com o mesmo conjunto de provedores e conte chamadas, falhas e envios.
