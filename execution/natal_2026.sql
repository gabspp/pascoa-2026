-- ============================================================
-- Santo Favo — Natal 2026 — Migração do banco
-- Rodar UMA vez no SQL Editor do Supabase (projeto da Páscoa).
-- Pode rodar de novo sem quebrar (usa IF NOT EXISTS / ON CONFLICT).
--
-- O que faz:
--   1. Colunas novas: campanha, antecedência, limite, entrega/retirada por data
--   2. Fecha o acesso público aos pedidos (falha de segurança da Páscoa)
--   3. Funções seguras que o site usa para criar e finalizar pedidos
--   4. Cadastro inicial do Natal (categorias, produtos, preços, datas, FAQs)
--
-- ANTES DE RODAR: confirmar que o site de brindes (/brindes-2026) NÃO usa as
-- tabelas pedidos / pedido_itens / clientes deste projeto.
-- ============================================================

BEGIN;

-- ── 1. Colunas novas ───────────────────────────────────────

-- campanha: separa Páscoa, Natal e as próximas datas
ALTER TABLE categorias ADD COLUMN IF NOT EXISTS campanha TEXT;
ALTER TABLE produtos   ADD COLUMN IF NOT EXISTS campanha TEXT;
ALTER TABLE pedidos    ADD COLUMN IF NOT EXISTS campanha TEXT;
ALTER TABLE faqs       ADD COLUMN IF NOT EXISTS campanha TEXT;

UPDATE categorias SET campanha = 'pascoa-2026' WHERE campanha IS NULL;
UPDATE produtos   SET campanha = 'pascoa-2026' WHERE campanha IS NULL;
UPDATE pedidos    SET campanha = 'pascoa-2026' WHERE campanha IS NULL;
UPDATE faqs       SET campanha = 'pascoa-2026' WHERE campanha IS NULL;

-- produtos: antecedência mínima em dias (NULL = regra das 17h do dia anterior)
-- e limite de unidades na campanha inteira (NULL = sem limite)
ALTER TABLE produtos ADD COLUMN IF NOT EXISTS antecedencia_dias INT;
ALTER TABLE produtos ADD COLUMN IF NOT EXISTS limite_unidades   INT;

-- datas: o que é possível em cada dia e horário especial ("até 12h")
ALTER TABLE datas_disponiveis ADD COLUMN IF NOT EXISTS permite_retirada BOOLEAN DEFAULT TRUE;
ALTER TABLE datas_disponiveis ADD COLUMN IF NOT EXISTS permite_entrega  BOOLEAN DEFAULT TRUE;
ALTER TABLE datas_disponiveis ADD COLUMN IF NOT EXISTS horario          TEXT;

-- pedidos: token secreto que só o navegador do cliente conhece
ALTER TABLE pedidos ADD COLUMN IF NOT EXISTS token UUID DEFAULT gen_random_uuid();

-- itens: tamanho escolhido (bolos)
ALTER TABLE pedido_itens ADD COLUMN IF NOT EXISTS variacao TEXT;


-- ── 2. Segurança: tirar o acesso público direto aos pedidos ─
-- O site passa a usar só as funções da seção 3. O admin continua usando as
-- políticas "admin_*" (usuário autenticado).

DROP POLICY IF EXISTS "public_insert_clientes" ON clientes;
DROP POLICY IF EXISTS "public_insert_pedidos"  ON pedidos;
DROP POLICY IF EXISTS "public_update_pedidos"  ON pedidos;
DROP POLICY IF EXISTS "public_select_pedidos"  ON pedidos;
DROP POLICY IF EXISTS "public_insert_itens"    ON pedido_itens;
DROP POLICY IF EXISTS "public_select_itens"    ON pedido_itens;

-- Admin: precisa ver produtos inativos e editar o cadastro
DROP POLICY IF EXISTS "admin_select_produtos" ON produtos;
CREATE POLICY "admin_select_produtos" ON produtos FOR SELECT TO authenticated USING (true);
DROP POLICY IF EXISTS "admin_update_produtos" ON produtos;
CREATE POLICY "admin_update_produtos" ON produtos FOR UPDATE TO authenticated USING (true);
DROP POLICY IF EXISTS "admin_update_itens" ON pedido_itens;
CREATE POLICY "admin_update_itens" ON pedido_itens FOR UPDATE TO authenticated USING (true);


-- ── 3. Funções do checkout ─────────────────────────────────
-- SECURITY DEFINER: rodam com permissão do dono, então o site consegue gravar
-- sem ter acesso de leitura às tabelas. Cada pedido só é alterado por quem tem
-- o token dele.

-- Configuração ativa
CREATE OR REPLACE FUNCTION campanha_ativa() RETURNS TEXT
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT valor FROM configuracoes WHERE chave = 'campanha_ativa'
$$;

-- Data de hoje no Rio
CREATE OR REPLACE FUNCTION hoje_rio() RETURNS DATE
LANGUAGE sql STABLE AS $$
  SELECT (now() AT TIME ZONE 'America/Sao_Paulo')::date
$$;

-- Status que contam como venda (não contam carrinhos abandonados nem cancelados)
CREATE OR REPLACE FUNCTION status_conta_venda(s TEXT) RETURNS BOOLEAN
LANGUAGE sql IMMUTABLE AS $$
  SELECT s NOT IN ('checkout_iniciado','endereco_preenchido','data_selecionada',
                   'pagamento_selecionado','cancelado')
$$;

-- Unidades restantes de cada produto com limite (público: só números)
CREATE OR REPLACE FUNCTION estoque_restante()
RETURNS TABLE (produto_id UUID, limite INT, vendidos INT, restante INT)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT p.id,
         p.limite_unidades,
         COALESCE(SUM(i.quantidade) FILTER (WHERE status_conta_venda(pe.status)), 0)::INT,
         GREATEST(p.limite_unidades
                  - COALESCE(SUM(i.quantidade) FILTER (WHERE status_conta_venda(pe.status)), 0), 0)::INT
  FROM produtos p
  LEFT JOIN pedido_itens i ON i.produto_id = p.id
  LEFT JOIN pedidos pe     ON pe.id = i.pedido_id AND pe.campanha = p.campanha
  WHERE p.limite_unidades IS NOT NULL
    AND p.campanha = campanha_ativa()
  GROUP BY p.id, p.limite_unidades
$$;

-- Etapa "Seus dados": cria cliente + pedido e devolve id e token
CREATE OR REPLACE FUNCTION checkout_iniciar(p_nome TEXT, p_whatsapp TEXT, p_subtotal NUMERIC)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_cliente UUID;
  v_pedido  UUID;
  v_token   UUID := gen_random_uuid();
BEGIN
  IF COALESCE(trim(p_nome), '') = '' OR COALESCE(trim(p_whatsapp), '') = '' THEN
    RAISE EXCEPTION 'DADOS_INVALIDOS';
  END IF;

  INSERT INTO clientes (nome, whatsapp, lgpd_consentimento)
  VALUES (left(trim(p_nome), 120), left(trim(p_whatsapp), 30), TRUE)
  RETURNING id INTO v_cliente;

  INSERT INTO pedidos (cliente_id, status, subtotal, campanha, token)
  VALUES (v_cliente, 'checkout_iniciado', p_subtotal, campanha_ativa(), v_token)
  RETURNING id INTO v_pedido;

  RETURN json_build_object('pedido_id', v_pedido, 'token', v_token);
END $$;

-- Etapas intermediárias: grava só os campos permitidos
CREATE OR REPLACE FUNCTION checkout_atualizar(p_id UUID, p_token UUID, p_dados JSONB)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_status TEXT := p_dados->>'status';
BEGIN
  IF v_status IS NOT NULL AND v_status NOT IN
     ('checkout_iniciado','endereco_preenchido','data_selecionada','pagamento_selecionado') THEN
    RAISE EXCEPTION 'STATUS_INVALIDO';
  END IF;

  UPDATE pedidos SET
    status            = COALESCE(v_status, status),
    tipo_entrega      = CASE WHEN p_dados ? 'tipo_entrega'      THEN p_dados->>'tipo_entrega'      ELSE tipo_entrega END,
    cep               = CASE WHEN p_dados ? 'cep'               THEN p_dados->>'cep'               ELSE cep END,
    logradouro        = CASE WHEN p_dados ? 'logradouro'        THEN p_dados->>'logradouro'        ELSE logradouro END,
    numero            = CASE WHEN p_dados ? 'numero'            THEN p_dados->>'numero'            ELSE numero END,
    complemento       = CASE WHEN p_dados ? 'complemento'       THEN p_dados->>'complemento'       ELSE complemento END,
    bairro            = CASE WHEN p_dados ? 'bairro'            THEN p_dados->>'bairro'            ELSE bairro END,
    cidade            = CASE WHEN p_dados ? 'cidade'            THEN p_dados->>'cidade'            ELSE cidade END,
    estado            = CASE WHEN p_dados ? 'estado'            THEN p_dados->>'estado'            ELSE estado END,
    frete             = CASE WHEN p_dados ? 'frete'             THEN (p_dados->>'frete')::NUMERIC  ELSE frete END,
    frete_a_confirmar = CASE WHEN p_dados ? 'frete_a_confirmar' THEN (p_dados->>'frete_a_confirmar')::BOOLEAN ELSE frete_a_confirmar END,
    data_entrega      = CASE WHEN p_dados ? 'data_entrega'      THEN (p_dados->>'data_entrega')::DATE ELSE data_entrega END,
    pagamento         = CASE WHEN p_dados ? 'pagamento'         THEN p_dados->>'pagamento'         ELSE pagamento END,
    observacao        = CASE WHEN p_dados ? 'observacao'        THEN left(p_dados->>'observacao', 1000) ELSE observacao END,
    subtotal          = CASE WHEN p_dados ? 'subtotal'          THEN (p_dados->>'subtotal')::NUMERIC ELSE subtotal END,
    updated_at        = now()
  WHERE id = p_id AND token = p_token AND NOT status_conta_venda(status);

  IF NOT FOUND THEN RAISE EXCEPTION 'PEDIDO_NAO_ENCONTRADO'; END IF;
END $$;

-- Etapa final: confere data, antecedência e limites; grava itens; gera código
-- p_itens: [{tipo, produto_id, nome, variacao, quantidade, preco_unitario, preco_total, config_caixa}]
CREATE OR REPLACE FUNCTION checkout_finalizar(p_id UUID, p_token UUID, p_itens JSONB, p_total NUMERIC)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_pedido   pedidos%ROWTYPE;
  v_data     datas_disponiveis%ROWTYPE;
  v_prefixo  TEXT;
  v_dia      TEXT;
  v_seq      INT;
  v_codigo   TEXT;
  r          RECORD;
BEGIN
  -- Uma finalização por vez (evita vender a mesma última unidade duas vezes)
  PERFORM pg_advisory_xact_lock(hashtext('checkout_finalizar'));

  SELECT * INTO v_pedido FROM pedidos WHERE id = p_id AND token = p_token FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'PEDIDO_NAO_ENCONTRADO'; END IF;
  IF status_conta_venda(v_pedido.status) THEN
    RETURN json_build_object('codigo', v_pedido.codigo);   -- clique duplo: devolve o mesmo código
  END IF;
  IF hoje_rio() > COALESCE((SELECT valor::date FROM configuracoes WHERE chave = 'ultimo_dia_pedidos'), '2999-12-31') THEN
    RAISE EXCEPTION 'PEDIDOS_ENCERRADOS';
  END IF;
  IF jsonb_typeof(p_itens) <> 'array' OR jsonb_array_length(p_itens) = 0 THEN
    RAISE EXCEPTION 'CARRINHO_VAZIO';
  END IF;

  IF v_pedido.tipo_entrega IS NULL
     OR (v_pedido.tipo_entrega <> 'entrega' AND v_pedido.tipo_entrega NOT LIKE 'retirada%') THEN
    RAISE EXCEPTION 'MODALIDADE_INVALIDA';
  END IF;

  -- Data: precisa estar liberada para a modalidade escolhida
  SELECT * INTO v_data FROM datas_disponiveis WHERE data = v_pedido.data_entrega AND ativo;
  IF NOT FOUND
     OR (v_pedido.tipo_entrega = 'entrega'      AND NOT COALESCE(v_data.permite_entrega,  TRUE))
     OR (v_pedido.tipo_entrega LIKE 'retirada%' AND NOT COALESCE(v_data.permite_retirada, TRUE)) THEN
    RAISE EXCEPTION 'DATA_INDISPONIVEL';
  END IF;

  -- Regra geral: até 17h vale para o dia seguinte; depois, só a partir de 2 dias
  IF (v_pedido.data_entrega < hoje_rio()
       + (CASE WHEN extract(hour FROM now() AT TIME ZONE 'America/Sao_Paulo') < 17 THEN 1 ELSE 2 END)) THEN
    RAISE EXCEPTION 'DATA_INDISPONIVEL';
  END IF;

  -- Antecedência e limite por produto
  FOR r IN
    SELECT p.id, p.nome, p.antecedencia_dias, p.limite_unidades,
           SUM((it->>'quantidade')::INT) AS qtd
    FROM jsonb_array_elements(p_itens) it
    JOIN produtos p ON p.id = NULLIF(it->>'produto_id','')::UUID
    GROUP BY p.id, p.nome, p.antecedencia_dias, p.limite_unidades
  LOOP
    IF r.antecedencia_dias IS NOT NULL
       AND v_pedido.data_entrega < hoje_rio() + r.antecedencia_dias THEN
      RAISE EXCEPTION 'ANTECEDENCIA:%:%', r.nome, r.antecedencia_dias;
    END IF;
    IF r.limite_unidades IS NOT NULL THEN
      IF r.qtd > (SELECT restante FROM estoque_restante() e WHERE e.produto_id = r.id) THEN
        RAISE EXCEPTION 'ESGOTADO:%:%', r.nome,
          (SELECT restante FROM estoque_restante() e WHERE e.produto_id = r.id);
      END IF;
    END IF;
  END LOOP;

  -- Itens
  INSERT INTO pedido_itens (pedido_id, tipo, produto_id, nome, variacao, quantidade,
                            preco_unitario, preco_total, config_caixa)
  SELECT p_id,
         COALESCE(it->>'tipo', 'produto'),
         NULLIF(it->>'produto_id','')::UUID,
         left(it->>'nome', 200),
         it->>'variacao',
         (it->>'quantidade')::INT,
         (it->>'preco_unitario')::NUMERIC,
         (it->>'preco_total')::NUMERIC,
         it->'config_caixa'
  FROM jsonb_array_elements(p_itens) it;

  -- Código: SFN-AAAAMMDD-NNNN
  v_prefixo := COALESCE((SELECT valor FROM configuracoes WHERE chave = 'prefixo_codigo'), 'SF');
  v_dia     := to_char(hoje_rio(), 'YYYYMMDD');
  SELECT COUNT(*) + 1 INTO v_seq FROM pedidos WHERE codigo LIKE v_prefixo || '-' || v_dia || '-%';
  v_codigo  := v_prefixo || '-' || v_dia || '-' || lpad(v_seq::TEXT, 4, '0');

  UPDATE pedidos
  SET status = 'finalizado', codigo = v_codigo, total = p_total, updated_at = now()
  WHERE id = p_id;

  RETURN json_build_object('codigo', v_codigo);
END $$;

REVOKE ALL ON FUNCTION checkout_iniciar(TEXT, TEXT, NUMERIC)        FROM PUBLIC;
REVOKE ALL ON FUNCTION checkout_atualizar(UUID, UUID, JSONB)        FROM PUBLIC;
REVOKE ALL ON FUNCTION checkout_finalizar(UUID, UUID, JSONB, NUMERIC) FROM PUBLIC;
REVOKE ALL ON FUNCTION estoque_restante()                           FROM PUBLIC;
GRANT EXECUTE ON FUNCTION checkout_iniciar(TEXT, TEXT, NUMERIC)        TO anon, authenticated;
GRANT EXECUTE ON FUNCTION checkout_atualizar(UUID, UUID, JSONB)        TO anon, authenticated;
GRANT EXECUTE ON FUNCTION checkout_finalizar(UUID, UUID, JSONB, NUMERIC) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION estoque_restante()                           TO anon, authenticated;
GRANT EXECUTE ON FUNCTION campanha_ativa()                             TO anon, authenticated;


-- ── 4. Cadastro do Natal ───────────────────────────────────

-- Configurações
INSERT INTO configuracoes (chave, valor) VALUES
  ('campanha_ativa',     'natal-2026'),
  ('prefixo_codigo',     'SFN'),
  ('ultimo_dia_pedidos', '2026-12-18'),
  ('endereco_retirada',  'Rua Arthur Bernardes, 26, loja B — Catete, Rio de Janeiro')
ON CONFLICT (chave) DO UPDATE SET valor = EXCLUDED.valor;

-- Desconto por quantidade (pães de mel avulsos) — mesma tabela dos brindes
DELETE FROM descontos_progressivos;
INSERT INTO descontos_progressivos (qtd_min, qtd_max, preco_unitario) VALUES
  (1,   24,   11.00),
  (25,  49,   10.50),
  (50,  99,   10.00),
  (100, NULL,  9.50);

-- Categorias: "caixas" e "pao-de-mel-avulso" passam para o Natal (os slugs são únicos)
INSERT INTO categorias (nome, slug, ordem, campanha) VALUES
  ('Caixinhas para presente', 'caixas',             1, 'natal-2026'),
  ('Pães de mel avulsos',     'pao-de-mel-avulso',  2, 'natal-2026'),
  ('Bolos',                   'bolos',              3, 'natal-2026'),
  ('Sobremesas de Natal',     'sobremesas-natal',   4, 'natal-2026'),
  ('Do cardápio',             'do-cardapio',        5, 'natal-2026')
ON CONFLICT (slug) DO UPDATE SET nome = EXCLUDED.nome, ordem = EXCLUDED.ordem, campanha = EXCLUDED.campanha;

-- Produtos da Páscoa saem do ar
UPDATE produtos SET ativo = FALSE WHERE campanha = 'pascoa-2026';

UPDATE produtos SET nome = 'Pavê de rabanada'
  WHERE campanha = 'natal-2026' AND nome = 'Pavê rabanada';
UPDATE produtos SET nome = 'Pavê de cupuaçu e castanha-do-pará'
  WHERE campanha = 'natal-2026' AND nome = 'Pavê de cupuaçu com castanha-do-pará';

-- Produtos do Natal. Os que ainda não têm preço entram INATIVOS (ativo = false):
-- definir o preço e ativar pelo admin.
-- Para evitar duplicar se o script rodar de novo, só insere se o nome não existir no Natal.
INSERT INTO produtos (campanha, categoria_slug, tipo, nome, subtitulo, descricao, preco, preco_min,
                      imagem_url, tag, tag_cor, cor_header, config, antecedencia_dias, limite_unidades,
                      ativo, ordem)
SELECT * FROM (VALUES
  -- Caixinhas (preço = R$ 5 da caixa + R$ 11 por pão de mel)
  ('natal-2026','caixas','caixa','Caixa com 3 pães de mel','Monte do seu jeito',
   'Escolha 3 pães de mel para presentear. Embalagem de Natal inclusa.',
   NULL::NUMERIC, 38.00::NUMERIC, 'img/caixa_3_pdm.jpg', NULL, NULL, 'verde', '{"tamanho":3}'::JSONB, NULL::INT, NULL::INT, TRUE, 1),
  ('natal-2026','caixas','caixa','Caixa com 6 pães de mel','Monte do seu jeito',
   'Escolha 6 pães de mel para um presente inesquecível. Embalagem de Natal inclusa.',
   NULL, 71.00, 'img/caixa_9_pdm.jpg', 'Mais pedida', 'verde', 'verde', '{"tamanho":6}', NULL, NULL, TRUE, 2),
  ('natal-2026','caixas','caixa','Caixa com 9 pães de mel','Monte do seu jeito',
   'Escolha 9 pães de mel. Perfeita para a família toda.',
   NULL, 104.00, 'img/caixa_9_pdm.jpg', NULL, NULL, 'amarelo', '{"tamanho":9}', NULL, NULL, TRUE, 3),
  ('natal-2026','caixas','caixa','Caixa com 15 pães de mel','Monte do seu jeito',
   'A caixa mais completa: 15 pães de mel à sua escolha.',
   NULL, 170.00, 'img/caixa_15_pdm.jpg', NULL, NULL, 'marrom', '{"tamanho":15}', NULL, NULL, TRUE, 4),

  -- Pães de mel avulsos (também são os sabores do montador de caixas)
  ('natal-2026','pao-de-mel-avulso','avulso','Pão de mel doce de leite com nozes','Validade: 12 dias',
   'Pão de mel com cobertura de chocolate, recheio de doce de leite e nozes.',
   11.00, NULL, 'img/ovo_pdm_doce_de_leite_com_nozes.jpg', NULL, NULL, 'amarelo', NULL, NULL, NULL, TRUE, 1),
  ('natal-2026','pao-de-mel-avulso','avulso','Pão de mel caramelo salgado','Validade: 12 dias',
   'Pão de mel com cobertura de chocolate e recheio de caramelo salgado.',
   11.00, NULL, 'img/ovo_pdm_caramelo.jpg', NULL, NULL, 'amarelo', NULL, NULL, NULL, TRUE, 2),
  ('natal-2026','pao-de-mel-avulso','avulso','Pão de mel Cajutella','Validade: 12 dias',
   'Pão de mel com recheio de creme de castanha de caju com chocolate.',
   11.00, NULL, 'img/barra_cajutella.jpg', NULL, NULL, 'amarelo', NULL, NULL, NULL, TRUE, 3),
  ('natal-2026','pao-de-mel-avulso','avulso','Pão de mel damasco','Validade: 12 dias',
   'Pão de mel com cobertura de chocolate e recheio de damasco.',
   11.00, NULL, 'img/ovo_casca-caramelo.jpg', NULL, NULL, 'amarelo', NULL, NULL, NULL, TRUE, 4),
  ('natal-2026','pao-de-mel-avulso','avulso','Pão de mel sem recheio','Validade: 12 dias',
   'O clássico: pão de mel com cobertura de chocolate.',
   11.00, NULL, 'img/ovo_casca-caramelo.jpg', NULL, NULL, 'amarelo', NULL, NULL, NULL, TRUE, 5),
  ('natal-2026','pao-de-mel-avulso','avulso','Pão de mel maracujá','Validade: 7 dias',
   'Pão de mel com cobertura de chocolate e recheio de maracujá.',
   11.00, NULL, 'img/ovo_casca-caramelo.jpg', NULL, NULL, 'amarelo', NULL, NULL, NULL, TRUE, 6),
  ('natal-2026','pao-de-mel-avulso','avulso','Pão de mel laranja','Validade: 7 dias',
   'Pão de mel com cobertura de chocolate e recheio de laranja.',
   11.00, NULL, 'img/ovo_casca-caramelo.jpg', NULL, NULL, 'amarelo', NULL, NULL, NULL, TRUE, 7),

  -- Bolos (P 15 cm / G 25 cm) — PREÇOS A DEFINIR
  ('natal-2026','bolos','simples','Bolo de chocolate','P (15 cm) ou G (25 cm)',
   'Bolo de chocolate Santo Favo.',
   NULL, NULL, 'img/barra.jpg', NULL, NULL, 'marrom',
   '{"variacoes":[{"nome":"P","descricao":"15 cm","preco":0},{"nome":"G","descricao":"25 cm","preco":0}]}', NULL, NULL, FALSE, 1),
  ('natal-2026','bolos','simples','Bolo de pão de mel','P (15 cm) ou G (25 cm)',
   'Bolo de pão de mel Santo Favo.',
   NULL, NULL, 'img/ovo_pdm_caramelo.jpg', NULL, NULL, 'amarelo',
   '{"variacoes":[{"nome":"P","descricao":"15 cm","preco":0},{"nome":"G","descricao":"25 cm","preco":0}]}', NULL, NULL, FALSE, 2),

  -- Sobremesas de Natal: 5 dias de antecedência, 10 unidades de cada no Natal — PREÇOS A DEFINIR
  ('natal-2026','sobremesas-natal','simples','Pão de mel de travessa','Sobremesa de Natal',
   'Pão de mel de travessa para a ceia. Encomende com 5 dias de antecedência.',
   NULL, NULL, 'img/ovo_pdm_doce_de_leite_com_nozes.jpg', 'Edição de Natal', 'rosa', 'rosa', NULL, 5, 10, FALSE, 1),
  ('natal-2026','sobremesas-natal','simples','Pavê de rabanada','Sobremesa de Natal',
   'Pavê com sabor de rabanada. Encomende com 5 dias de antecedência.',
   NULL, NULL, 'img/ovo_casca-caramelo.jpg', 'Edição de Natal', 'rosa', 'rosa', NULL, 5, 10, FALSE, 2),
  ('natal-2026','sobremesas-natal','simples','Pavê de cupuaçu e castanha-do-pará','Sobremesa de Natal',
   'Pavê de cupuaçu com castanha-do-pará. Encomende com 5 dias de antecedência.',
   NULL, NULL, 'img/barra_cajutella.jpg', 'Edição de Natal', 'rosa', 'rosa', NULL, 5, 10, FALSE, 3),

  -- Do cardápio — PREÇOS A DEFINIR
  ('natal-2026','do-cardapio','simples','Crocante de pão de mel','Do cardápio',
   'Crocante de pão de mel.', NULL, NULL, 'img/barra.jpg', NULL, NULL, 'amarelo', NULL, NULL, NULL, FALSE, 1),
  ('natal-2026','do-cardapio','simples','Barra de chocolate recheada','Do cardápio',
   'Barra de chocolate recheada.', NULL, NULL, 'img/barra_caramelo.jpg', NULL, NULL, 'marrom', NULL, NULL, NULL, FALSE, 2),
  ('natal-2026','do-cardapio','simples','Barrinhas','Do cardápio',
   'Barrinhas Santo Favo.', NULL, NULL, 'img/barra.jpg', NULL, NULL, 'verde', NULL, NULL, NULL, FALSE, 3)
) AS v(campanha, categoria_slug, tipo, nome, subtitulo, descricao, preco, preco_min, imagem_url, tag,
       tag_cor, cor_header, config, antecedencia_dias, limite_unidades, ativo, ordem)
WHERE NOT EXISTS (SELECT 1 FROM produtos p WHERE p.campanha = v.campanha AND p.nome = v.nome);

-- Descrições das sobremesas
UPDATE produtos SET subtitulo = 'Aprox. 1,3 kg · serve 8 pessoas',
  descricao = 'Mousse de doce de leite, massa de pão de mel e ganache de chocolate. A versão gelada e cremosa da nossa especialidade, para dividir com a família e os amigos.'
  WHERE campanha = 'natal-2026' AND nome = 'Pão de mel de travessa';
UPDATE produtos SET subtitulo = 'Aprox. 1,3 kg · serve 8 pessoas',
  descricao = 'Creme de doce de leite, rabanada, torrada de brioche caramelizada e chantilly. Isso mesmo: um pavê de rabanada! Uma sobremesa que une dois ícones dos doces de Natal numa experiência que só a gente poderia te proporcionar.'
  WHERE campanha = 'natal-2026' AND nome = 'Pavê de rabanada';
UPDATE produtos SET subtitulo = 'Aprox. 1,3 kg · serve 8 pessoas',
  descricao = 'Creme branco, castanha-do-pará, geleia de cupuaçu, biscoito champanhe e ganache de chocolate. O pavê em outro nível! A combinação que dá orgulho de ser brasileiro: a riqueza da castanha-do-pará com a leve acidez do cupuaçu, amarradas por um chocolate intenso feito na casa.'
  WHERE campanha = 'natal-2026' AND nome = 'Pavê de cupuaçu e castanha-do-pará';

-- Fotos de Natal
UPDATE produtos p SET imagem_url = v.img
FROM (VALUES
  ('Caixa com 3 pães de mel',              'img/natal/card/caixa_3.jpg'),
  ('Caixa com 6 pães de mel',              'img/natal/card/caixa_6_adesivo.jpg'),
  ('Caixa com 9 pães de mel',              'img/natal/card/caixa_9.jpg'),
  ('Caixa com 15 pães de mel',             'img/natal/card/caixa_15.jpg'),
  ('Pão de mel doce de leite com nozes',   'img/dln_quadrado.jpg'),
  ('Pão de mel caramelo salgado',          'img/car_quadrado.jpg'),
  ('Pão de mel Cajutella',                 'img/caju_quadrado.jpg'),
  ('Pão de mel damasco',                   'img/natal/card/pao_de_mel_damasco.jpg'),
  ('Pão de mel sem recheio',               'img/sr_quadrado.jpg'),
  ('Pão de mel maracujá',                  'img/mar_quadrado.jpg'),
  ('Pão de mel laranja',                   'img/lar_quadrado.jpg'),
  ('Bolo de chocolate',                    'img/natal/card/bolo_chocolate.jpg'),
  ('Bolo de pão de mel',                   'img/natal/card/bolo_pao_de_mel.jpg'),
  ('Pão de mel de travessa',               'img/natal/card/pao_de_mel_travessa.jpg'),
  ('Pavê de rabanada',                     'img/natal/card/pave_rabanada.jpg'),
  ('Pavê de cupuaçu e castanha-do-pará',   'img/natal/card/pave_cupuacu_castanha.jpg'),
  ('Barrinhas',                            'img/natal/card/barrinhas.jpg'),
  ('Barra de chocolate recheada',          'img/barras_caramelo_cajutella.jpg')
) AS v(nome, img)
WHERE p.campanha = 'natal-2026' AND p.nome = v.nome;

-- Datas de dezembro
--   retirada: todos os dias, menos segunda
--   entrega:  terça a sábado
--   24 e 31: até 12h
--   25/12: fechado
INSERT INTO datas_disponiveis (data, ativo, permite_retirada, permite_entrega, horario)
SELECT d::date,
       TRUE,
       TRUE,
       extract(isodow FROM d) BETWEEN 2 AND 6,
       CASE WHEN d::date IN ('2026-12-24','2026-12-31') THEN 'até 12h' END
FROM generate_series('2026-12-01'::date, '2026-12-31'::date, interval '1 day') d
WHERE extract(isodow FROM d) <> 1          -- segunda fechada
  AND d::date <> '2026-12-25'
ON CONFLICT (data) DO NOTHING;   -- não sobrescreve ajustes feitos no admin

-- FAQs do Natal (as da Páscoa ficam guardadas e saem do ar)
UPDATE faqs SET ativo = FALSE WHERE campanha = 'pascoa-2026';
INSERT INTO faqs (pergunta, resposta, ordem, campanha)
SELECT * FROM (VALUES
  ('Como faço meu pedido?',
   'Escolha seus produtos na loja, monte suas caixinhas, preencha seus dados e envie o pedido pelo WhatsApp. Nossa equipe confirma tudo com você por lá.', 1, 'natal-2026'),
  ('Qual a antecedência para encomendar?',
   'Pães de mel, caixinhas e bolos: até as 17h do dia anterior. Sobremesas de Natal: com 5 dias de antecedência.', 2, 'natal-2026'),
  ('Onde faço a retirada?',
   'Na nossa loja do Catete: Rua Arthur Bernardes, 26, loja B. Retiradas todos os dias, menos às segundas. Nos dias 24 e 31 de dezembro, até as 12h. Dia 25 a loja fica fechada.', 3, 'natal-2026'),
  ('Vocês entregam?',
   'Sim, na cidade do Rio de Janeiro, de terça a sábado (inclusive 24 e 31 de dezembro). O valor do frete depende do bairro e aparece no pedido.', 4, 'natal-2026'),
  ('As sobremesas de Natal são limitadas?',
   'Sim. Fazemos poucas unidades de cada sabor neste Natal. Quando acabar, o produto aparece como esgotado no site.', 5, 'natal-2026'),
  ('Qual a validade dos pães de mel?',
   'Doce de leite com nozes, caramelo salgado, Cajutella, damasco e sem recheio: 12 dias. Maracujá e laranja: 7 dias.', 6, 'natal-2026'),
  ('Até quando posso fazer meu pedido?',
   'Recebemos pedidos de Natal até 18 de dezembro.', 2, 'natal-2026'),
  ('Os produtos contêm glúten?',
   'Nossos pães de mel contêm glúten. Se você tiver alguma restrição alimentar, fale com a gente antes de fazer o pedido.', 9, 'natal-2026'),
  ('Posso alterar ou cancelar meu pedido?',
   'Alterações são bem-vindas com antecedência. Fale com a gente pelo WhatsApp o quanto antes e faremos o possível para ajudar.', 10, 'natal-2026'),
  ('Como funciona a caixinha para presente?',
   'Você escolhe o tamanho (3, 6, 9 ou 15 pães de mel) e os sabores. O preço é R$ 11 por pão de mel mais R$ 5 da caixa.', 7, 'natal-2026'),
  ('Quais as formas de pagamento?',
   'Pix ou cartão de crédito. O pagamento é combinado com a nossa equipe pelo WhatsApp depois do envio do pedido.', 8, 'natal-2026')
) AS v(pergunta, resposta, ordem, campanha)
WHERE NOT EXISTS (SELECT 1 FROM faqs f WHERE f.campanha = v.campanha AND f.pergunta = v.pergunta);

-- ── Ajustes de 01/12: categorias e outras delícias ──
-- Categorias: ordem e nomes
UPDATE categorias SET ordem = 1, nome = 'Caixinhas para presente' WHERE slug = 'caixas';
UPDATE categorias SET ordem = 2, nome = 'Sobremesas de Natal'     WHERE slug = 'sobremesas-natal';
UPDATE categorias SET ordem = 3, nome = 'Bolos'                   WHERE slug = 'bolos';
UPDATE categorias SET ordem = 4, nome = 'Pães de mel'             WHERE slug = 'pao-de-mel-avulso';
UPDATE categorias SET ordem = 5, nome = 'Outras delícias'         WHERE slug = 'do-cardapio';

-- Outras delícias
UPDATE produtos SET preco = 26, ordem = 1
  WHERE campanha = 'natal-2026' AND nome = 'Crocante de pão de mel';

-- Barrinhas: um produto só, o cliente escolhe o sabor (cada sabor vira um item na cesta)
UPDATE produtos SET
  nome       = 'Barrinha',
  subtitulo  = '4 sabores · escolha o seu',
  descricao  = 'Barrinhas de chocolate Santo Favo. Escolha o seu sabor favorito.',
  preco      = 22,
  imagem_url = 'img/natal/card/barrinhas.jpg',
  ordem      = 2,
  config     = '{"rotulo": "Escolha o sabor", "variacoes": [
                 {"nome": "Fudge e framboesa", "preco": 22},
                 {"nome": "Amendoim", "preco": 22},
                 {"nome": "Doce de leite, queijo e ameixa", "preco": 22, "imagem": "img/natal/card/barrinha_queijo_ameixa_cortada.jpg"},
                 {"nome": "Avelã, café e banana", "preco": 22, "imagem": "img/natal/card/barrinha_avela_cortada.jpg"}
               ]}'::jsonb
  WHERE campanha = 'natal-2026' AND nome IN ('Barrinhas', 'Barrinha');

UPDATE produtos SET
  nome       = 'Barra de chocolate recheada de caramelo salgado',
  descricao  = 'Barra de chocolate Santo Favo recheada de caramelo salgado.',
  preco      = 55,
  imagem_url = 'img/barra_caramelo.jpg',
  ordem      = 3
  WHERE campanha = 'natal-2026'
    AND nome IN ('Barra de chocolate recheada', 'Barra de chocolate recheada de caramelo salgado');

-- ── Ajustes de 01/12: fotos quadradas nos cards ──
UPDATE produtos p SET
  imagem_url = v.quadrado,
  config     = COALESCE(p.config, '{}'::jsonb) || jsonb_build_object('foto', v.foto)
FROM (VALUES
  ('Caixa com 3 pães de mel',                         'img/natal/quadrado/caixa_3.jpg',               'img/natal/card/caixa_3.jpg'),
  ('Caixa com 6 pães de mel',                         'img/natal/quadrado/caixa_6_adesivo.jpg',       'img/natal/card/caixa_6_adesivo.jpg'),
  ('Caixa com 9 pães de mel',                         'img/natal/quadrado/caixa_9.jpg',               'img/natal/card/caixa_9.jpg'),
  ('Caixa com 15 pães de mel',                        'img/natal/quadrado/caixa_15.jpg',              'img/natal/card/caixa_15.jpg'),
  ('Bolo de chocolate',                               'img/natal/quadrado/bolo_chocolate.jpg',        'img/natal/card/bolo_chocolate.jpg'),
  ('Bolo de pão de mel',                              'img/natal/quadrado/bolo_pao_de_mel.jpg',       'img/natal/card/bolo_pao_de_mel.jpg'),
  ('Pavê de rabanada',                                'img/natal/quadrado/pave_rabanada.jpg',         'img/natal/card/pave_rabanada.jpg'),
  ('Pavê de cupuaçu e castanha-do-pará',              'img/natal/quadrado/pave_cupuacu_castanha.jpg', 'img/natal/card/pave_cupuacu_castanha.jpg'),
  ('Pão de mel de travessa',                          'img/natal/quadrado/pao_de_mel_travessa.jpg',   'img/natal/card/pao_de_mel_travessa.jpg'),
  ('Pão de mel damasco',                              'img/natal/quadrado/pao_de_mel_damasco.jpg',    'img/natal/card/pao_de_mel_damasco.jpg'),
  ('Barrinha',                                        'img/natal/quadrado/barrinhas.jpg',             'img/natal/card/barrinhas.jpg'),
  ('Barra de chocolate recheada de caramelo salgado', 'img/natal/quadrado/barra_caramelo.jpg',        'img/barra_caramelo.jpg'),
  ('Crocante de pão de mel',                          'img/natal/quadrado/barra.jpg',                 'img/barra.jpg')
) AS v(nome, quadrado, foto)
WHERE p.campanha = 'natal-2026' AND p.nome = v.nome;

COMMIT;

-- ===== Ajustes de 01/12: fotos de Natal da barra e do crocante =====
UPDATE produtos p SET imagem_url = v.quadrado,
  config = COALESCE(p.config,'{}'::jsonb) || jsonb_build_object('foto', v.foto)
FROM (VALUES
  ('Barra de chocolate recheada de caramelo salgado', 'img/natal/quadrado/barra_caramelo.jpg', 'img/natal/card/barra_caramelo.jpg'),
  ('Crocante de pão de mel',                          'img/natal/quadrado/crocante.jpg',       'img/natal/card/crocante.jpg')
) AS v(nome, quadrado, foto)
WHERE p.campanha = 'natal-2026' AND p.nome = v.nome;

-- ===== Ajustes de 02/12: damasco R$ 12, retiradas, validade =====
BEGIN;

-- 1. Damasco
UPDATE produtos SET preco = 12
WHERE campanha = 'natal-2026' AND nome = 'Pão de mel damasco';

-- 2. Datas
-- Segundas 7, 14 e 21: só retirada (entrega continua de terça a sábado)
INSERT INTO datas_disponiveis (data, ativo, permite_retirada, permite_entrega, horario)
VALUES ('2026-12-07', TRUE, TRUE, FALSE, NULL),
       ('2026-12-14', TRUE, TRUE, FALSE, NULL),
       ('2026-12-21', TRUE, TRUE, FALSE, NULL)
ON CONFLICT (data) DO UPDATE SET ativo = TRUE, permite_retirada = TRUE;

-- 25, 28 e 31: loja fechada, sem retirada nem entrega
UPDATE datas_disponiveis SET ativo = FALSE WHERE data IN ('2026-12-25', '2026-12-28', '2026-12-31');

-- 3. Sobremesas: validade e conservação (aparece no card e na janela do produto)
UPDATE produtos
SET config = COALESCE(config, '{}'::jsonb) || '{"conservacao":"Validade de 3 dias, sempre na geladeira"}'::jsonb
WHERE campanha = 'natal-2026' AND categoria_slug = 'sobremesas-natal';

-- FAQs
UPDATE faqs SET resposta = 'Na nossa loja do Catete: Rua Arthur Bernardes, 26, loja B. Retiradas todos os dias até 30 de dezembro, menos nos dias 25 e 28, quando a loja fica fechada. No dia 24, até as 12h.'
WHERE campanha = 'natal-2026' AND pergunta = 'Onde faço a retirada?';

UPDATE faqs SET pergunta = 'Qual a validade dos produtos?',
  resposta = 'Pães de mel: 12 dias a partir da fabricação (doce de leite com nozes, caramelo salgado, Cajutella, damasco e sem recheio). Maracujá e laranja: 7 dias. Sobremesas de Natal: 3 dias, sempre na geladeira.'
WHERE campanha = 'natal-2026' AND pergunta IN ('Qual a validade dos pães de mel?', 'Qual a validade dos produtos?');

UPDATE faqs SET resposta = 'Você escolhe o tamanho (3, 6, 9 ou 15 pães de mel) e os sabores. O preço é R$ 5 da caixa mais R$ 11 por pão de mel (o de damasco é R$ 12).'
WHERE campanha = 'natal-2026' AND pergunta = 'Como funciona a caixinha para presente?';

UPDATE faqs SET resposta = 'Sim, na cidade do Rio de Janeiro, de terça a sábado, até 30 de dezembro (inclusive no dia 24). O valor do frete depende do bairro e aparece no pedido.'
WHERE campanha = 'natal-2026' AND pergunta = 'Vocês entregam?';

COMMIT;

-- ===== Ajustes de 02/12: damasco a R$ 12 fixo =====
UPDATE produtos SET preco = 12, is_especial_mes = TRUE
WHERE campanha = 'natal-2026' AND nome = 'Pão de mel damasco';

-- ===== Ajustes de 02/12: fechamento do pedido mais robusto =====
BEGIN;

DROP FUNCTION IF EXISTS checkout_finalizar(UUID, UUID, JSONB, NUMERIC);

CREATE FUNCTION checkout_finalizar(p_id UUID, p_token UUID, p_itens JSONB, p_total NUMERIC, p_dados JSONB DEFAULT NULL)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_pedido   pedidos%ROWTYPE;
  v_data     datas_disponiveis%ROWTYPE;
  v_prefixo  TEXT;
  v_dia      TEXT;
  v_seq      INT;
  v_codigo   TEXT;
  r          RECORD;
BEGIN
  -- Uma finalização por vez (evita vender a mesma última unidade duas vezes)
  PERFORM pg_advisory_xact_lock(hashtext('checkout_finalizar'));

  SELECT * INTO v_pedido FROM pedidos WHERE id = p_id AND token = p_token FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'PEDIDO_NAO_ENCONTRADO'; END IF;
  IF status_conta_venda(v_pedido.status) THEN
    RETURN json_build_object('codigo', v_pedido.codigo);   -- clique duplo: devolve o mesmo código
  END IF;

  -- Grava de uma vez os dados do fechamento (modalidade, data, endereço, pagamento...).
  -- Assim o pedido não depende de nenhuma etapa intermediária ter sido salva.
  IF p_dados IS NOT NULL THEN
    PERFORM checkout_atualizar(p_id, p_token, p_dados - 'status');
    SELECT * INTO v_pedido FROM pedidos WHERE id = p_id;
  END IF;
  IF hoje_rio() > COALESCE((SELECT valor::date FROM configuracoes WHERE chave = 'ultimo_dia_pedidos'), '2999-12-31') THEN
    RAISE EXCEPTION 'PEDIDOS_ENCERRADOS';
  END IF;
  IF jsonb_typeof(p_itens) <> 'array' OR jsonb_array_length(p_itens) = 0 THEN
    RAISE EXCEPTION 'CARRINHO_VAZIO';
  END IF;

  IF v_pedido.tipo_entrega IS NULL
     OR (v_pedido.tipo_entrega <> 'entrega' AND v_pedido.tipo_entrega NOT LIKE 'retirada%') THEN
    RAISE EXCEPTION 'MODALIDADE_INVALIDA';
  END IF;

  -- Data: precisa estar liberada para a modalidade escolhida
  SELECT * INTO v_data FROM datas_disponiveis WHERE data = v_pedido.data_entrega AND ativo;
  IF NOT FOUND
     OR (v_pedido.tipo_entrega = 'entrega'      AND NOT COALESCE(v_data.permite_entrega,  TRUE))
     OR (v_pedido.tipo_entrega LIKE 'retirada%' AND NOT COALESCE(v_data.permite_retirada, TRUE)) THEN
    RAISE EXCEPTION 'DATA_INDISPONIVEL';
  END IF;

  -- Regra geral: até 17h vale para o dia seguinte; depois, só a partir de 2 dias
  IF (v_pedido.data_entrega < hoje_rio()
       + (CASE WHEN extract(hour FROM now() AT TIME ZONE 'America/Sao_Paulo') < 17 THEN 1 ELSE 2 END)) THEN
    RAISE EXCEPTION 'DATA_INDISPONIVEL';
  END IF;

  -- Antecedência e limite por produto
  FOR r IN
    SELECT p.id, p.nome, p.antecedencia_dias, p.limite_unidades,
           SUM((it->>'quantidade')::INT) AS qtd
    FROM jsonb_array_elements(p_itens) it
    JOIN produtos p ON p.id = NULLIF(it->>'produto_id','')::UUID
    GROUP BY p.id, p.nome, p.antecedencia_dias, p.limite_unidades
  LOOP
    IF r.antecedencia_dias IS NOT NULL
       AND v_pedido.data_entrega < hoje_rio() + r.antecedencia_dias THEN
      RAISE EXCEPTION 'ANTECEDENCIA:%:%', r.nome, r.antecedencia_dias;
    END IF;
    IF r.limite_unidades IS NOT NULL THEN
      IF r.qtd > (SELECT restante FROM estoque_restante() e WHERE e.produto_id = r.id) THEN
        RAISE EXCEPTION 'ESGOTADO:%:%', r.nome,
          (SELECT restante FROM estoque_restante() e WHERE e.produto_id = r.id);
      END IF;
    END IF;
  END LOOP;

  -- Itens
  INSERT INTO pedido_itens (pedido_id, tipo, produto_id, nome, variacao, quantidade,
                            preco_unitario, preco_total, config_caixa)
  SELECT p_id,
         COALESCE(it->>'tipo', 'produto'),
         NULLIF(it->>'produto_id','')::UUID,
         left(it->>'nome', 200),
         it->>'variacao',
         (it->>'quantidade')::INT,
         (it->>'preco_unitario')::NUMERIC,
         (it->>'preco_total')::NUMERIC,
         it->'config_caixa'
  FROM jsonb_array_elements(p_itens) it;

  -- Código: SFN-AAAAMMDD-NNNN
  v_prefixo := COALESCE((SELECT valor FROM configuracoes WHERE chave = 'prefixo_codigo'), 'SF');
  v_dia     := to_char(hoje_rio(), 'YYYYMMDD');
  -- Maior número do dia + 1 (contar os pedidos repetia códigos quando um pedido era excluído)
  SELECT COALESCE(MAX(NULLIF(split_part(codigo, '-', 3), '')::INT), 0) + 1 INTO v_seq
  FROM pedidos WHERE codigo LIKE v_prefixo || '-' || v_dia || '-%';
  v_codigo  := v_prefixo || '-' || v_dia || '-' || lpad(v_seq::TEXT, 4, '0');

  UPDATE pedidos
  SET status = 'finalizado', codigo = v_codigo, total = p_total, updated_at = now()
  WHERE id = p_id;

  RETURN json_build_object('codigo', v_codigo);
END $$;

REVOKE ALL ON FUNCTION checkout_finalizar(UUID, UUID, JSONB, NUMERIC, JSONB) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION checkout_finalizar(UUID, UUID, JSONB, NUMERIC, JSONB) TO anon, authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;

-- ===== Ajustes de 02/12: prazo até meio-dia (substitui o bloco anterior) =====
BEGIN;

DROP FUNCTION IF EXISTS checkout_finalizar(UUID, UUID, JSONB, NUMERIC);
DROP FUNCTION IF EXISTS checkout_finalizar(UUID, UUID, JSONB, NUMERIC, JSONB);

CREATE FUNCTION checkout_finalizar(p_id UUID, p_token UUID, p_itens JSONB, p_total NUMERIC, p_dados JSONB DEFAULT NULL)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_pedido   pedidos%ROWTYPE;
  v_data     datas_disponiveis%ROWTYPE;
  v_prefixo  TEXT;
  v_dia      TEXT;
  v_seq      INT;
  v_codigo   TEXT;
  r          RECORD;
BEGIN
  -- Uma finalização por vez (evita vender a mesma última unidade duas vezes)
  PERFORM pg_advisory_xact_lock(hashtext('checkout_finalizar'));

  SELECT * INTO v_pedido FROM pedidos WHERE id = p_id AND token = p_token FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'PEDIDO_NAO_ENCONTRADO'; END IF;
  IF status_conta_venda(v_pedido.status) THEN
    RETURN json_build_object('codigo', v_pedido.codigo);   -- clique duplo: devolve o mesmo código
  END IF;

  -- Grava de uma vez os dados do fechamento (modalidade, data, endereço, pagamento...).
  -- Assim o pedido não depende de nenhuma etapa intermediária ter sido salva.
  IF p_dados IS NOT NULL THEN
    PERFORM checkout_atualizar(p_id, p_token, p_dados - 'status');
    SELECT * INTO v_pedido FROM pedidos WHERE id = p_id;
  END IF;
  IF hoje_rio() > COALESCE((SELECT valor::date FROM configuracoes WHERE chave = 'ultimo_dia_pedidos'), '2999-12-31') THEN
    RAISE EXCEPTION 'PEDIDOS_ENCERRADOS';
  END IF;
  IF jsonb_typeof(p_itens) <> 'array' OR jsonb_array_length(p_itens) = 0 THEN
    RAISE EXCEPTION 'CARRINHO_VAZIO';
  END IF;

  IF v_pedido.tipo_entrega IS NULL
     OR (v_pedido.tipo_entrega <> 'entrega' AND v_pedido.tipo_entrega NOT LIKE 'retirada%') THEN
    RAISE EXCEPTION 'MODALIDADE_INVALIDA';
  END IF;

  -- Data: precisa estar liberada para a modalidade escolhida
  SELECT * INTO v_data FROM datas_disponiveis WHERE data = v_pedido.data_entrega AND ativo;
  IF NOT FOUND
     OR (v_pedido.tipo_entrega = 'entrega'      AND NOT COALESCE(v_data.permite_entrega,  TRUE))
     OR (v_pedido.tipo_entrega LIKE 'retirada%' AND NOT COALESCE(v_data.permite_retirada, TRUE)) THEN
    RAISE EXCEPTION 'DATA_INDISPONIVEL';
  END IF;

  -- Regra geral: até meio-dia vale para o dia seguinte; depois, só a partir de 2 dias
  IF (v_pedido.data_entrega < hoje_rio()
       + (CASE WHEN extract(hour FROM now() AT TIME ZONE 'America/Sao_Paulo') < 12 THEN 1 ELSE 2 END)) THEN
    RAISE EXCEPTION 'DATA_INDISPONIVEL';
  END IF;

  -- Antecedência e limite por produto
  FOR r IN
    SELECT p.id, p.nome, p.antecedencia_dias, p.limite_unidades,
           SUM((it->>'quantidade')::INT) AS qtd
    FROM jsonb_array_elements(p_itens) it
    JOIN produtos p ON p.id = NULLIF(it->>'produto_id','')::UUID
    GROUP BY p.id, p.nome, p.antecedencia_dias, p.limite_unidades
  LOOP
    IF r.antecedencia_dias IS NOT NULL
       AND v_pedido.data_entrega < hoje_rio() + r.antecedencia_dias THEN
      RAISE EXCEPTION 'ANTECEDENCIA:%:%', r.nome, r.antecedencia_dias;
    END IF;
    IF r.limite_unidades IS NOT NULL THEN
      IF r.qtd > (SELECT restante FROM estoque_restante() e WHERE e.produto_id = r.id) THEN
        RAISE EXCEPTION 'ESGOTADO:%:%', r.nome,
          (SELECT restante FROM estoque_restante() e WHERE e.produto_id = r.id);
      END IF;
    END IF;
  END LOOP;

  -- Itens
  INSERT INTO pedido_itens (pedido_id, tipo, produto_id, nome, variacao, quantidade,
                            preco_unitario, preco_total, config_caixa)
  SELECT p_id,
         COALESCE(it->>'tipo', 'produto'),
         NULLIF(it->>'produto_id','')::UUID,
         left(it->>'nome', 200),
         it->>'variacao',
         (it->>'quantidade')::INT,
         (it->>'preco_unitario')::NUMERIC,
         (it->>'preco_total')::NUMERIC,
         it->'config_caixa'
  FROM jsonb_array_elements(p_itens) it;

  -- Código: SFN-AAAAMMDD-NNNN
  v_prefixo := COALESCE((SELECT valor FROM configuracoes WHERE chave = 'prefixo_codigo'), 'SF');
  v_dia     := to_char(hoje_rio(), 'YYYYMMDD');
  -- Maior número do dia + 1 (contar os pedidos repetia códigos quando um pedido era excluído)
  SELECT COALESCE(MAX(NULLIF(split_part(codigo, '-', 3), '')::INT), 0) + 1 INTO v_seq
  FROM pedidos WHERE codigo LIKE v_prefixo || '-' || v_dia || '-%';
  v_codigo  := v_prefixo || '-' || v_dia || '-' || lpad(v_seq::TEXT, 4, '0');

  UPDATE pedidos
  SET status = 'finalizado', codigo = v_codigo, total = p_total, updated_at = now()
  WHERE id = p_id;

  RETURN json_build_object('codigo', v_codigo);
END $$;

REVOKE ALL ON FUNCTION checkout_finalizar(UUID, UUID, JSONB, NUMERIC, JSONB) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION checkout_finalizar(UUID, UUID, JSONB, NUMERIC, JSONB) TO anon, authenticated;

UPDATE faqs SET resposta = 'Pães de mel, caixinhas e bolos: até o meio-dia do dia anterior. Sobremesas de Natal: com 5 dias de antecedência.'
WHERE campanha = 'natal-2026' AND pergunta = 'Qual a antecedência para encomendar?';

NOTIFY pgrst, 'reload schema';

COMMIT;
