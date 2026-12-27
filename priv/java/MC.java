import tlc2.value.impl.TupleValue;
import tlc2.value.impl.UserValue;
import tlc2.value.impl.Value;

// Optional TLC operator override for the VIEW of MC. Only TLC's fingerprint
// walk sees these wrappers. States, properties and traces use the real values.
public final class MC {
    private static final ThreadLocal<Cache> local = new ThreadLocal<>();

    public static Value GlaCached(Value view) {
        return view instanceof TupleValue ? new View((TupleValue) view) : view;
    }

    private static final class View extends UserValue {
        private final TupleValue tuple;

        View(TupleValue tuple) {
            super(null);
            this.tuple = tuple;
        }

        @Override
        public long fingerPrint(long prefix) {
            Cache cache = local.get();
            if (cache == null || cache.slots.length != tuple.elems.length) {
                cache = new Cache(tuple.elems.length);
                local.set(cache);
            }
            for (int i = 0; i < cache.slots.length; i++) {
                cache.slots[i].value = tuple.elems[i];
            }
            // Let TLC itself encode the tuple header, indices and values.
            long result = cache.tuple.fingerPrint(prefix);
            assert result == tuple.fingerPrint(prefix);
            return result;
        }
    }

    private static final class Cache {
        final Slot[] slots;
        final TupleValue tuple;

        Cache(int size) {
            slots = new Slot[size];
            for (int i = 0; i < size; i++) slots[i] = new Slot();
            tuple = new TupleValue(slots);
        }
    }

    private static final class Slot extends UserValue {
        Value value;
        private Value previous;
        private long before, after;

        Slot() {
            super(null);
        }

        @Override
        public long fingerPrint(long prefix) {
            // Sibling successors share immutable values. Even for the same
            // object the answer can differ if anything to its left changed.
            if (value == previous && prefix == before) return after;
            long result = value.fingerPrint(prefix);
            previous = value;
            before = prefix;
            after = result;
            return result;
        }
    }
}
