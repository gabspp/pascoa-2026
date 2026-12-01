-- ============================================================
-- Santo Favo — Natal 2026 — Atualização de 01/12
-- Para quem já rodou a primeira versão do natal_2026.sql.
-- NÃO mexe em preços, datas, produtos ativos/inativos nem pedidos.
--
-- O que faz:
--   1. Renomeia os pavês ("Pavê de rabanada", "Pavê de cupuaçu e castanha-do-pará")
--   2. Peso, porções e descrição das três sobremesas
--   3. Fotos de Natal em todos os produtos (crocante segue sem foto própria)
--   4. Prazo final de pedidos: 18/12 (a loja e o banco recusam pedidos depois disso)
--   5. Novas perguntas no FAQ
-- Pode rodar mais de uma vez.
-- ============================================================

BEGIN;

-- 1. Nomes
UPDATE produtos SET nome = 'Pavê de rabanada'
  WHERE campanha = 'natal-2026' AND nome = 'Pavê rabanada';
UPDATE produtos SET nome = 'Pavê de cupuaçu e castanha-do-pará'
  WHERE campanha = 'natal-2026' AND nome = 'Pavê de cupuaçu com castanha-do-pará';

-- 2 e 3. Descrições e fotos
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

-- 4. Prazo final de pedidos
INSERT INTO configuracoes (chave, valor) VALUES ('ultimo_dia_pedidos', '2026-12-18')
ON CONFLICT (chave) DO UPDATE SET valor = EXCLUDED.valor;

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

-- 5. FAQ
INSERT INTO faqs (pergunta, resposta, ordem, campanha)
SELECT * FROM (VALUES
  ('Até quando posso fazer meu pedido?',
   'Recebemos pedidos de Natal até 18 de dezembro.', 2, 'natal-2026'),
  ('Os produtos contêm glúten?',
   'Nossos pães de mel contêm glúten. Se você tiver alguma restrição alimentar, fale com a gente antes de fazer o pedido.', 9, 'natal-2026'),
  ('Posso alterar ou cancelar meu pedido?',
   'Alterações são bem-vindas com antecedência. Fale com a gente pelo WhatsApp o quanto antes e faremos o possível para ajudar.', 10, 'natal-2026')
) AS v(pergunta, resposta, ordem, campanha)
WHERE NOT EXISTS (SELECT 1 FROM faqs f WHERE f.campanha = v.campanha AND f.pergunta = v.pergunta);

COMMIT;
