Before I can plan this I need one answer, because the spec does not say it: the production.yaml of this repository has no entry for the exchange rates capability (fx-rates), so I do not know what kind of thing it is. Is fx-rates a read from an outside provider that we only cache, or does this service own and write the rates (our own source of truth)? That decides what a cache in front of it has to guarantee, so I will not guess it.

Which class is fx-rates?
